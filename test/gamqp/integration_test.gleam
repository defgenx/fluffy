//// End-to-end tests against a real broker. They run only when
//// GAMQP_TEST_URI is set, e.g. `amqp://guest:guest@localhost:5672`.

import gamqp/amqp091/basic
import gamqp/amqp091/channel
import gamqp/amqp091/confirm
import gamqp/amqp091/connection
import gamqp/amqp091/core
import gamqp/amqp091/event
import gamqp/amqp091/exchange
import gamqp/amqp091/message
import gamqp/amqp091/queue
import gamqp/amqp091/table
import gamqp/amqp091/tx
import gleam/bit_array
import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/option.{None, Some}

@external(erlang, "gamqp_test_ffi", "getenv")
fn getenv(name: String) -> Result(String, Nil)

fn with_broker(test_body: fn(connection.Config) -> a) -> Nil {
  case getenv("GAMQP_TEST_URI") {
    Error(Nil) -> Nil
    Ok(uri) -> {
      let assert Ok(config) = connection.from_uri(uri)
      let _ = test_body(config)
      Nil
    }
  }
}

fn with_channel(
  test_body: fn(connection.Connection, channel.Channel) -> a,
) -> Nil {
  use config <- with_broker
  let assert Ok(conn) = connection.open(config)
  let assert Ok(ch) = channel.open(conn)
  let _ = test_body(conn, ch)
  let assert Ok(Nil) = connection.close(conn)
  Nil
}

fn range(from: Int, to: Int) -> List(Int) {
  case from > to {
    True -> []
    False -> [from, ..range(from + 1, to)]
  }
}

fn unique(prefix: String) -> String {
  prefix <> "-" <> int.to_string(int.random(1_000_000_000))
}

fn temporary_queue(ch: channel.Channel) -> String {
  let assert Ok(declared) = queue.declare(ch, "", queue.temporary_options())
  declared.name
}

fn publish(ch: channel.Channel, routing_key: String, msg: message.Message) {
  let assert Ok(_) =
    basic.publish(
      ch,
      exchange: "",
      routing_key:,
      message: msg,
      options: basic.publish_options(),
    )
  Nil
}

fn next_delivery(subject) -> event.Delivery {
  let assert Ok(event.Delivered(delivery)) = process.receive(subject, 2000)
  delivery
}

pub fn handshake_test() {
  use config <- with_broker
  let assert Ok(conn) =
    connection.open(connection.Config(..config, name: Some("gamqp tests")))
  let assert Ok(table.LongString("RabbitMQ")) =
    table.get(connection.server_properties(conn), "product")
  assert connection.frame_max(conn) > 0
  assert connection.is_open(conn)
  let assert Ok(Nil) = connection.close(conn)
  let assert Ok(Nil) = connection.close(conn)
  assert eventually(fn() { !connection.is_open(conn) })
}

pub fn amqplain_test() {
  use config <- with_broker
  let assert Ok(conn) =
    connection.open(
      connection.Config(..config, auth_mechanism: connection.AmqPlain),
    )
  let assert Ok(Nil) = connection.close(conn)
}

pub fn wrong_password_test() {
  use config <- with_broker
  let assert Error(core.AuthenticationFailed(_)) =
    connection.open(connection.Config(..config, password: "not the password"))
}

pub fn unknown_vhost_test() {
  use config <- with_broker
  let assert Error(core.ConnectionClosed(530, _)) =
    connection.open(connection.Config(..config, virtual_host: "nope"))
}

pub fn nothing_listening_test() {
  use config <- with_broker
  let assert Error(core.ConnectionFailed(_)) =
    connection.open(connection.Config(..config, port: 1))
}

pub fn publish_and_get_test() {
  use _, ch <- with_channel
  let q = temporary_queue(ch)
  let assert Ok(None) = basic.get(ch, q, no_ack: False)

  let sent =
    message.text("hello")
    |> message.persistent
    |> message.correlation_id("abc")
    |> message.headers([
      #("attempt", table.Int32(3)),
      #("tags", table.Array([table.LongString("a")])),
    ])
  publish(ch, q, sent)
  publish(ch, q, message.text("second"))

  let assert Ok(Some(fetched)) = basic.get(ch, q, no_ack: False)
  assert fetched.message_count == 1
  assert fetched.delivery.payload == <<"hello":utf8>>
  assert fetched.delivery.routing_key == q
  assert fetched.delivery.properties == sent.properties
  let assert Ok(Nil) =
    basic.ack(ch, fetched.delivery.delivery_tag, multiple: False)

  let assert Ok(Some(second)) = basic.get(ch, q, no_ack: True)
  assert second.delivery.payload == <<"second":utf8>>
  let assert Ok(None) = basic.get(ch, q, no_ack: False)
}

pub fn consume_test() {
  use _, ch <- with_channel
  let q = temporary_queue(ch)
  let subject = process.new_subject()
  let assert Ok(Nil) = basic.qos(ch, prefetch_count: 10, global: False)
  let assert Ok(tag) =
    basic.consume(ch, queue: q, subject:, options: basic.consume_options())

  list.each([1, 2, 3], fn(i) { publish(ch, q, message.text(int.to_string(i))) })
  let payloads =
    list.map([1, 2, 3], fn(_) {
      let delivery = next_delivery(subject)
      assert delivery.consumer_tag == tag
      let assert Ok(Nil) = basic.ack(ch, delivery.delivery_tag, multiple: False)
      delivery.payload
    })
  assert payloads == [<<"1":utf8>>, <<"2":utf8>>, <<"3":utf8>>]

  let assert Ok(Nil) = basic.cancel(ch, tag)
  let assert Ok(event.Cancelled(cancelled)) = process.receive(subject, 1000)
  assert cancelled == tag
}

pub fn nack_requeues_test() {
  use _, ch <- with_channel
  let q = temporary_queue(ch)
  publish(ch, q, message.text("again"))
  let assert Ok(Some(first)) = basic.get(ch, q, no_ack: False)
  let assert Ok(Nil) =
    basic.nack(ch, first.delivery.delivery_tag, multiple: False, requeue: True)
  let assert Ok(Some(second)) = basic.get(ch, q, no_ack: False)
  assert second.delivery.redelivered
  let assert Ok(Nil) =
    basic.reject(ch, second.delivery.delivery_tag, requeue: False)
  let assert Ok(None) = basic.get(ch, q, no_ack: False)
}

pub fn large_message_test() {
  use conn, ch <- with_channel
  let q = temporary_queue(ch)
  let size = connection.frame_max(conn) * 3 + 17
  let body =
    bit_array.concat(list.repeat(<<"0123456789abcdef":utf8>>, size / 16))
  publish(ch, q, message.new(body))
  let assert Ok(Some(fetched)) = basic.get(ch, q, no_ack: True)
  assert fetched.delivery.payload == body
}

pub fn empty_message_test() {
  use _, ch <- with_channel
  let q = temporary_queue(ch)
  publish(ch, q, message.new(<<>>))
  let assert Ok(Some(fetched)) = basic.get(ch, q, no_ack: True)
  assert fetched.delivery.payload == <<>>
}

pub fn routing_test() {
  use _, ch <- with_channel
  let x = unique("gamqp.topic")
  let options =
    exchange.DeclareOptions(..exchange.declare_options(), durable: False)
  let assert Ok(Nil) = exchange.declare(ch, x, exchange.Topic, options)
  let assert Ok(Nil) = exchange.check(ch, x)
  let q = temporary_queue(ch)
  let assert Ok(Nil) =
    queue.bind(ch, queue: q, exchange: x, routing_key: "logs.*", arguments: [])

  let send = fn(key) {
    let assert Ok(_) =
      basic.publish(
        ch,
        exchange: x,
        routing_key: key,
        message: message.text(key),
        options: basic.publish_options(),
      )
  }
  let _ = send("logs.error")
  let _ = send("metrics.cpu")
  let assert Ok(Some(fetched)) = basic.get(ch, q, no_ack: True)
  assert fetched.delivery.routing_key == "logs.error"
  assert fetched.delivery.exchange == x
  let assert Ok(None) = basic.get(ch, q, no_ack: True)

  let assert Ok(Nil) =
    queue.unbind(
      ch,
      queue: q,
      exchange: x,
      routing_key: "logs.*",
      arguments: [],
    )
  let _ = send("logs.error")
  let assert Ok(None) = basic.get(ch, q, no_ack: True)
  let assert Ok(Nil) = exchange.delete(ch, x, if_unused: False)
}

pub fn exchange_to_exchange_test() {
  use _, ch <- with_channel
  let source = unique("gamqp.source")
  let destination = unique("gamqp.destination")
  let options =
    exchange.DeclareOptions(..exchange.declare_options(), durable: False)
  let assert Ok(Nil) = exchange.declare(ch, source, exchange.Fanout, options)
  let assert Ok(Nil) =
    exchange.declare(ch, destination, exchange.Fanout, options)
  let assert Ok(Nil) =
    exchange.bind(ch, destination:, source:, routing_key: "", arguments: [])
  let q = temporary_queue(ch)
  let assert Ok(Nil) =
    queue.bind(
      ch,
      queue: q,
      exchange: destination,
      routing_key: "",
      arguments: [],
    )
  let assert Ok(_) =
    basic.publish(
      ch,
      exchange: source,
      routing_key: "",
      message: message.text("via e2e"),
      options: basic.publish_options(),
    )
  let assert Ok(Some(_)) = basic.get(ch, q, no_ack: True)
  let assert Ok(Nil) =
    exchange.unbind(ch, destination:, source:, routing_key: "", arguments: [])
  let assert Ok(Nil) = exchange.delete(ch, source, if_unused: False)
  let assert Ok(Nil) = exchange.delete(ch, destination, if_unused: False)
}

pub fn purge_and_delete_test() {
  use _, ch <- with_channel
  let q = unique("gamqp.purge")
  let assert Ok(declared) = queue.declare(ch, q, queue.declare_options())
  assert declared.name == q
  publish(ch, q, message.text("a"))
  publish(ch, q, message.text("b"))
  let assert Ok(2) = queue.purge(ch, q)
  publish(ch, q, message.text("c"))
  let assert Ok(1) = queue.delete(ch, q, if_unused: False, if_empty: False)
}

pub fn channel_error_test() {
  use conn, ch <- with_channel
  let assert Error(core.ChannelClosed(404, _)) =
    queue.check(ch, unique("missing"))
  let assert Error(core.NotOpen) = queue.check(ch, "whatever")
  // The connection survives a channel error.
  let assert Ok(ch2) = channel.open(conn)
  let q = temporary_queue(ch2)
  let assert Ok(_) = queue.check(ch2, q)
  let assert Ok(Nil) = channel.close(ch2)
  let assert Ok(Nil) = channel.close(ch2)
}

pub fn confirms_test() {
  use _, ch <- with_channel
  let q = temporary_queue(ch)
  let confirms = process.new_subject()
  let assert Error(core.InvalidArgument(_)) = confirm.wait(ch, timeout: 1000)
  let assert Ok(Nil) = confirm.select(ch)
  let assert Ok(Nil) = confirm.subscribe(ch, confirms)
  let sequences =
    list.map(range(1, 50), fn(i) {
      let assert Ok(seq) =
        basic.publish(
          ch,
          exchange: "",
          routing_key: q,
          message: message.text(int.to_string(i)),
          options: basic.publish_options(),
        )
      seq
    })
  assert sequences == range(1, 50)
  let assert Ok(Nil) = confirm.wait(ch, timeout: 5000)
  let assert Ok(event.Acked(_, _)) = process.receive(confirms, 1000)
  let assert Ok(Nil) = confirm.wait(ch, timeout: 1000)
}

pub fn mandatory_return_test() {
  use _, ch <- with_channel
  let returns = process.new_subject()
  let assert Ok(Nil) = basic.on_return(ch, returns)
  let assert Ok(_) =
    basic.publish(
      ch,
      exchange: "",
      routing_key: unique("nobody-home"),
      message: message.text("lost"),
      options: basic.PublishOptions(..basic.publish_options(), mandatory: True),
    )
  let assert Ok(returned) = process.receive(returns, 2000)
  assert returned.reply_code == 312
  assert returned.payload == <<"lost":utf8>>
}

pub fn transactions_test() {
  use _, ch <- with_channel
  let q = temporary_queue(ch)
  let assert Ok(Nil) = tx.select(ch)
  publish(ch, q, message.text("rolled back"))
  let assert Ok(Nil) = tx.rollback(ch)
  publish(ch, q, message.text("committed"))
  let assert Ok(Nil) = tx.commit(ch)
  let assert Ok(Some(fetched)) = basic.get(ch, q, no_ack: True)
  assert fetched.delivery.payload == <<"committed":utf8>>
  let assert Ok(None) = basic.get(ch, q, no_ack: True)
}

pub fn many_channels_test() {
  use conn, _ <- with_channel
  let channels =
    list.map(range(1, 20), fn(_) {
      let assert Ok(ch) = channel.open(conn)
      ch
    })
  list.each(channels, fn(ch) {
    let q = temporary_queue(ch)
    publish(ch, q, message.text("x"))
    let assert Ok(Some(_)) = basic.get(ch, q, no_ack: True)
    let assert Ok(Nil) = channel.close(ch)
  })
}

pub fn closing_cancels_consumers_test() {
  use config <- with_broker
  let assert Ok(conn) = connection.open(config)
  let assert Ok(ch) = channel.open(conn)
  let q = temporary_queue(ch)
  let subject = process.new_subject()
  let assert Ok(tag) =
    basic.consume(ch, queue: q, subject:, options: basic.consume_options())
  let assert Ok(Nil) = connection.close(conn)
  let assert Ok(event.Cancelled(cancelled)) = process.receive(subject, 1000)
  assert cancelled == tag
  let assert Error(core.NotOpen) = channel.open(conn)
}

pub fn deleting_the_queue_cancels_the_consumer_test() {
  use _, ch <- with_channel
  let q = unique("gamqp.cancel-notify")
  let assert Ok(_) = queue.declare(ch, q, queue.declare_options())
  let subject = process.new_subject()
  let assert Ok(tag) =
    basic.consume(ch, queue: q, subject:, options: basic.consume_options())
  let assert Ok(0) = queue.delete(ch, q, if_unused: False, if_empty: False)
  let assert Ok(event.Cancelled(cancelled)) = process.receive(subject, 2000)
  assert cancelled == tag
}

pub fn heartbeats_keep_the_connection_alive_test() {
  use config <- with_broker
  let assert Ok(conn) =
    connection.open(connection.Config(..config, heartbeat: 1))
  assert connection.heartbeat(conn) == 1
  process.sleep(3500)
  let assert Ok(ch) = channel.open(conn)
  let assert Ok(Nil) = channel.close(ch)
  let assert Ok(Nil) = connection.close(conn)
}

pub fn names_too_long_are_rejected_test() {
  use _, ch <- with_channel
  let name = bit_array.concat(list.repeat(<<"q":utf8>>, 300))
  let assert Ok(name) = bit_array.to_string(name)
  let assert Error(core.InvalidArgument(_)) =
    queue.declare(ch, name, queue.declare_options())
  // Nothing was sent, so the channel is still usable.
  let _ = temporary_queue(ch)
  Nil
}

/// Retries `check` for up to two seconds.
fn eventually(check: fn() -> Bool) -> Bool {
  eventually_loop(check, 40)
}

fn eventually_loop(check: fn() -> Bool, attempts: Int) -> Bool {
  case check(), attempts {
    True, _ -> True
    False, 0 -> False
    False, _ -> {
      process.sleep(50)
      eventually_loop(check, attempts - 1)
    }
  }
}

pub fn consumer_is_cancelled_when_its_owner_exits_test() {
  use _, ch <- with_channel
  // Not auto-delete: cancelling the last consumer would delete the queue.
  let assert Ok(declared) =
    queue.declare(
      ch,
      "",
      queue.DeclareOptions(..queue.temporary_options(), auto_delete: False),
    )
  let q = declared.name
  publish(ch, q, message.text("one"))
  publish(ch, q, message.text("two"))
  let received = process.new_subject()
  let pid =
    process.spawn_unlinked(fn() {
      let subject = process.new_subject()
      let assert Ok(_) =
        basic.consume(ch, queue: q, subject:, options: basic.consume_options())
      // Takes both messages and never acks them.
      let assert Ok(event.Delivered(_)) = process.receive(subject, 2000)
      let assert Ok(event.Delivered(_)) = process.receive(subject, 2000)
      process.send(received, Nil)
      process.sleep_forever()
    })
  let assert Ok(Nil) = process.receive(received, 5000)
  let assert Ok(declared) = queue.check(ch, q)
  assert declared.consumer_count == 1
  assert declared.message_count == 0

  process.kill(pid)
  // The consumer is gone and its two deliveries are back in the queue,
  // without waiting for the channel to close.
  assert eventually(fn() {
    let assert Ok(declared) = queue.check(ch, q)
    declared.consumer_count == 0 && declared.message_count == 2
  })
  let assert Ok(Some(fetched)) = basic.get(ch, q, no_ack: True)
  assert fetched.delivery.redelivered
}

pub fn closing_a_busy_channel_keeps_the_connection_test() {
  use conn, ch <- with_channel
  let q = temporary_queue(ch)
  list.each(range(1, 3000), fn(_) { publish(ch, q, message.text("flood")) })
  let assert Ok(busy) = channel.open(conn)
  let subject = process.new_subject()
  let options = basic.ConsumeOptions(..basic.consume_options(), no_ack: True)
  let assert Ok(_) = basic.consume(busy, queue: q, subject:, options:)
  let assert Ok(event.Delivered(_)) = process.receive(subject, 2000)
  // Deliveries are still streaming in when the close goes out.
  let assert Ok(Nil) = channel.close(busy)
  // Closing the consumer deleted the auto-delete queue; the other channel
  // must still work.
  let assert Error(core.ChannelClosed(404, _)) = queue.check(ch, q)
  assert connection.is_open(conn)
  let assert Ok(_) = channel.open(conn)
}

pub fn connection_closes_when_its_owner_returns_test() {
  use config <- with_broker
  let handoff = process.new_subject()
  process.spawn_unlinked(fn() {
    let assert Ok(conn) = connection.open(config)
    process.send(handoff, conn)
  })
  let assert Ok(conn) = process.receive(handoff, 5000)
  assert eventually(fn() { !connection.is_open(conn) })
}

pub fn consumers_hear_about_an_owner_crash_test() {
  use config <- with_broker
  let handoff = process.new_subject()
  let deliveries = process.new_subject()
  let owner =
    process.spawn_unlinked(fn() {
      let assert Ok(conn) = connection.open(config)
      let assert Ok(ch) = channel.open(conn)
      let assert Ok(declared) = queue.declare(ch, "", queue.temporary_options())
      process.send(handoff, #(ch, declared.name))
      process.sleep_forever()
    })
  let assert Ok(#(ch, q)) = process.receive(handoff, 5000)
  let assert Ok(tag) =
    basic.consume(
      ch,
      queue: q,
      subject: deliveries,
      options: basic.consume_options(),
    )
  process.kill(owner)
  let assert Ok(event.Cancelled(cancelled)) = process.receive(deliveries, 2000)
  assert cancelled == tag
}

pub fn concurrent_close_test() {
  use config <- with_broker
  let assert Ok(conn) = connection.open(config)
  let done = process.new_subject()
  list.each([1, 2, 3], fn(_) {
    process.spawn(fn() { process.send(done, connection.close(conn)) })
  })
  list.each([1, 2, 3], fn(_) {
    let assert Ok(Ok(Nil)) = process.receive(done, 5000)
  })
  assert !connection.is_open(conn)
}

pub fn out_of_range_values_are_rejected_test() {
  use _, ch <- with_channel
  let assert Error(core.InvalidArgument(_)) =
    basic.qos(ch, prefetch_count: 70_000, global: False)
  let assert Error(core.InvalidArgument(_)) =
    basic.qos(ch, prefetch_count: -1, global: False)
  let assert Ok(Nil) = basic.qos(ch, prefetch_count: 65_535, global: False)
}

pub fn named_subject_consumer_survives_its_process_test() {
  use _, ch <- with_channel
  let q = temporary_queue(ch)
  let name = process.new_name("gamqp_test_consumer")
  let subject = process.named_subject(name)
  let registered = process.new_subject()
  let first =
    process.spawn_unlinked(fn() {
      let assert Ok(Nil) = process.register(process.self(), name)
      process.send(registered, Nil)
      process.sleep_forever()
    })
  let assert Ok(Nil) = process.receive(registered, 2000)
  let options = basic.ConsumeOptions(..basic.consume_options(), no_ack: True)
  let assert Ok(_) = basic.consume(ch, queue: q, subject:, options:)

  // The process holding the name dies and this one takes the name over.
  process.kill(first)
  assert eventually(fn() { process.register(process.self(), name) == Ok(Nil) })
  publish(ch, q, message.text("after restart"))
  let delivery = next_delivery(subject)
  assert delivery.payload == <<"after restart":utf8>>
  let assert Ok(Nil) = process.unregister(name)
}

pub fn exit_signal_closes_the_connection_test() {
  use config <- with_broker
  let assert Ok(conn) = connection.open(config)
  let assert Ok(ch) = channel.open(conn)
  let q = temporary_queue(ch)
  let subject = process.new_subject()
  let assert Ok(tag) =
    basic.consume(ch, queue: q, subject:, options: basic.consume_options())
  process.send_abnormal_exit(connection.pid(conn), "stop")
  let assert Ok(event.Cancelled(cancelled)) = process.receive(subject, 2000)
  assert cancelled == tag
  assert eventually(fn() { !connection.is_open(conn) })
}

pub fn connection_can_be_given_away_test() {
  use config <- with_broker
  let handoff = process.new_subject()
  let keeper = process.new_subject()
  let new_owner =
    process.spawn_unlinked(fn() {
      let stop = process.new_subject()
      process.send(keeper, stop)
      process.receive_forever(stop)
    })
  let assert Ok(stop) = process.receive(keeper, 2000)
  let opener =
    process.spawn_unlinked(fn() {
      let assert Ok(conn) = connection.open(config)
      let assert Ok(Nil) = connection.give_away(conn, to: new_owner)
      process.send(handoff, conn)
    })
  let assert Ok(conn) = process.receive(handoff, 5000)
  assert eventually(fn() { !process.is_alive(opener) })
  // The opener is gone and the connection is still usable.
  let assert Ok(ch) = channel.open(conn)
  let assert Ok(Nil) = channel.close(ch)
  // It follows its new owner.
  process.send(stop, Nil)
  assert eventually(fn() { !connection.is_open(conn) })
}

pub fn calls_racing_a_channel_close_get_an_answer_test() {
  use conn, ch <- with_channel
  let assert Ok(shared) = channel.open(conn)
  let q = temporary_queue(ch)
  let results = process.new_subject()
  let workers = range(1, 8)
  list.each(workers, fn(_) {
    process.spawn(fn() {
      let outcomes =
        list.map(range(1, 50), fn(_) { exchange.check(shared, "amq.direct") })
      process.send(results, outcomes)
    })
  })
  let assert Ok(Nil) = channel.close(shared)
  list.each(workers, fn(_) {
    let assert Ok(outcomes) = process.receive(results, 5000)
    // Each call either made it before the close or was refused: none is
    // left hanging, and none gets someone else's reply.
    assert list.all(outcomes, fn(outcome) {
      outcome == Ok(Nil) || outcome == Error(core.NotOpen)
    })
  })
  let assert Ok(_) = queue.check(ch, q)
}

pub fn non_utf8_properties_round_trip_test() {
  use _, ch <- with_channel
  // What a property set from raw bytes (r, 0xE9, p) by another client looks
  // like once delivered.
  let odd = "r\u{F7E9}p"
  let q = temporary_queue(ch)
  let sent =
    message.text("odd")
    |> message.correlation_id(odd)
    |> message.message_id(odd)
  publish(ch, q, sent)
  let assert Ok(Some(fetched)) = basic.get(ch, q, no_ack: True)
  assert fetched.delivery.properties == sent.properties
}

pub fn broker_refuses_non_utf8_names_test() {
  use config <- with_broker
  let assert Ok(conn) = connection.open(config)
  let assert Ok(ch) = channel.open(conn)
  // RabbitMQ 4 only takes UTF-8 names. The 501 shows the raw byte went out
  // rather than the escape character, which is valid UTF-8.
  let assert Error(core.ConnectionClosed(501, _)) =
    queue.declare(ch, "r\u{F7E9}p", queue.temporary_options())
}
