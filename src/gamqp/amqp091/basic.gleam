//// Publishing, consuming, fetching and acknowledging messages.

import gamqp/amqp091/channel.{type Channel}
import gamqp/amqp091/core.{type AmqpError}
import gamqp/amqp091/event.{type ConsumerMessage, type Delivery, Delivery}
import gamqp/amqp091/internal/client
import gamqp/amqp091/internal/method
import gamqp/amqp091/internal/rpc
import gamqp/amqp091/message.{type Message}
import gamqp/amqp091/table.{type Table}
import gleam/erlang/process.{type Subject}
import gleam/option.{type Option, None, Some}

pub type PublishOptions {
  PublishOptions(
    /// Return the message (see `on_return`) when no queue is bound for it.
    mandatory: Bool,
    /// Not supported by RabbitMQ, which closes the connection when it is set.
    immediate: Bool,
  )
}

pub fn publish_options() -> PublishOptions {
  PublishOptions(mandatory: False, immediate: False)
}

/// Publishes `message` to `exchange` ("" is the default exchange, which
/// routes straight to the queue named by the routing key).
///
/// The call returns once the frames are written. In confirm mode it returns
/// the message's sequence number; otherwise 0.
pub fn publish(
  channel: Channel,
  exchange exchange: String,
  routing_key routing_key: String,
  message message: Message,
  options options: PublishOptions,
) -> Result(Int, AmqpError) {
  client.publish(
    channel,
    method.BasicPublish(
      exchange,
      routing_key,
      options.mandatory,
      options.immediate,
    ),
    message.properties,
    message.payload,
  )
}

/// Sends unroutable `mandatory` messages to `subject`. Replaces any previous
/// listener on this channel.
pub fn on_return(
  channel: Channel,
  subject: Subject(event.Returned),
) -> Result(Nil, AmqpError) {
  client.set_return_listener(channel, subject)
}

/// Limits how many unacknowledged deliveries the broker sends. With `global`
/// the limit is shared by every consumer on the channel; otherwise it
/// applies to each consumer started after this call.
pub fn qos(
  channel: Channel,
  prefetch_count prefetch_count: Int,
  global global: Bool,
) -> Result(Nil, AmqpError) {
  case
    rpc.send(
      channel,
      method.BasicQos(0, prefetch_count, global),
      False,
      client.NoHook,
    )
  {
    Ok(method.BasicQosOk) -> Ok(Nil)
    Ok(other) -> rpc.unexpected(other)
    Error(e) -> Error(e)
  }
}

pub type ConsumeOptions {
  ConsumeOptions(
    /// Leave empty to let the broker pick one.
    consumer_tag: String,
    /// The broker considers messages acknowledged as soon as it sends them.
    no_ack: Bool,
    /// Fail if anyone else consumes from the queue.
    exclusive: Bool,
    /// Consumer arguments such as `x-priority` or `x-stream-offset`.
    arguments: Table,
  )
}

pub fn consume_options() -> ConsumeOptions {
  ConsumeOptions(
    consumer_tag: "",
    no_ack: False,
    exclusive: False,
    arguments: [],
  )
}

/// Starts a consumer that sends every delivery to `subject` and returns its
/// tag. `subject` also gets `Cancelled` when the consumer stops for any
/// reason, so a receive loop knows when to end.
///
/// When the process that created `subject` exits, the consumer is cancelled
/// and its unacknowledged deliveries go back to the queue. A named subject
/// is left alone, so a restarted process can pick up where it left off.
pub fn consume(
  channel: Channel,
  queue queue: String,
  subject subject: Subject(ConsumerMessage),
  options options: ConsumeOptions,
) -> Result(String, AmqpError) {
  let m =
    method.BasicConsume(
      queue:,
      consumer_tag: options.consumer_tag,
      no_local: False,
      no_ack: options.no_ack,
      exclusive: options.exclusive,
      nowait: False,
      arguments: options.arguments,
    )
  case rpc.send(channel, m, False, client.RegisterConsumer(subject)) {
    Ok(method.BasicConsumeOk(tag)) -> Ok(tag)
    Ok(other) -> rpc.unexpected(other)
    Error(e) -> Error(e)
  }
}

/// Stops a consumer. Deliveries already sent to it may still be in its
/// mailbox, followed by `Cancelled`.
pub fn cancel(
  channel: Channel,
  consumer_tag: String,
) -> Result(Nil, AmqpError) {
  case
    rpc.send(
      channel,
      method.BasicCancel(consumer_tag, False),
      False,
      client.RemoveConsumer,
    )
  {
    Ok(method.BasicCancelOk(_)) -> Ok(Nil)
    Ok(other) -> rpc.unexpected(other)
    Error(e) -> Error(e)
  }
}

pub type Fetched {
  Fetched(delivery: Delivery, message_count: Int)
}

/// Fetches one message, or `None` when the queue is empty. Prefer
/// `consume` for anything beyond occasional polling.
pub fn get(
  channel: Channel,
  queue: String,
  no_ack no_ack: Bool,
) -> Result(Option(Fetched), AmqpError) {
  case client.call(channel, method.BasicGet(queue, no_ack), client.NoHook) {
    Ok(client.GetReply(
      method.BasicGetOk(delivery_tag, redelivered, exchange, key, count),
      properties,
      payload,
    )) ->
      Ok(
        Some(Fetched(
          Delivery(
            consumer_tag: "",
            delivery_tag:,
            redelivered:,
            exchange:,
            routing_key: key,
            properties:,
            payload:,
          ),
          count,
        )),
      )
    Ok(client.MethodReply(method.BasicGetEmpty)) -> Ok(None)
    Ok(client.MethodReply(other)) | Ok(client.GetReply(other, ..)) ->
      rpc.unexpected(other)
    Error(e) -> Error(e)
  }
}

/// With `multiple`, also acknowledges every earlier delivery on the channel.
pub fn ack(
  channel: Channel,
  delivery_tag: Int,
  multiple multiple: Bool,
) -> Result(Nil, AmqpError) {
  client.cast(channel, method.BasicAck(delivery_tag, multiple), client.NoHook)
}

/// Rejects one or (with `multiple`) several deliveries. Without `requeue`
/// they are dropped or dead-lettered.
pub fn nack(
  channel: Channel,
  delivery_tag: Int,
  multiple multiple: Bool,
  requeue requeue: Bool,
) -> Result(Nil, AmqpError) {
  client.cast(
    channel,
    method.BasicNack(delivery_tag, multiple, requeue),
    client.NoHook,
  )
}

/// The standard, single-message form of `nack`.
pub fn reject(
  channel: Channel,
  delivery_tag: Int,
  requeue requeue: Bool,
) -> Result(Nil, AmqpError) {
  client.cast(channel, method.BasicReject(delivery_tag, requeue), client.NoHook)
}

/// Asks the broker to redeliver every unacknowledged message on the channel.
pub fn recover(
  channel: Channel,
  requeue requeue: Bool,
) -> Result(Nil, AmqpError) {
  case rpc.send(channel, method.BasicRecover(requeue), False, client.NoHook) {
    Ok(method.BasicRecoverOk) -> Ok(Nil)
    Ok(other) -> rpc.unexpected(other)
    Error(e) -> Error(e)
  }
}
