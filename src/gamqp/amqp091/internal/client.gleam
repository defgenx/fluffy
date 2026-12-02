//// The connection process: handshake, channel multiplexing, content
//// reassembly, confirms and heartbeats. See docs/architecture.md.

import gamqp
import gamqp/amqp091/core.{
  type AmqpError, AuthenticationFailed, ConnectionClosed, ConnectionFailed,
  ConnectionLost, InvalidArgument, NoChannelAvailable, NotOpen, ProtocolError,
  ProtocolMismatch, Timeout,
}
import gamqp/amqp091/event.{type ConsumerMessage}
import gamqp/amqp091/internal/codec
import gamqp/amqp091/internal/frame.{type Frame}
import gamqp/amqp091/internal/method.{type Method}
import gamqp/amqp091/internal/socket.{type Socket}
import gamqp/amqp091/message.{type Properties}
import gamqp/amqp091/table.{type Table}
import gamqp/amqp091/tls.{type TlsConfig}
import gleam/bit_array
import gleam/bool
import gleam/dict.{type Dict}
import gleam/erlang/atom
import gleam/erlang/process.{type Pid, type Subject}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/result
import gleam/set.{type Set}
import gleam/string

pub type Mechanism {
  Plain
  AmqPlain
  External
}

pub type Settings {
  Settings(
    host: String,
    port: Int,
    username: String,
    password: String,
    virtual_host: String,
    mechanism: Mechanism,
    tls: Option(TlsConfig),
    heartbeat: Int,
    frame_max: Int,
    channel_max: Int,
    connection_timeout: Int,
    call_timeout: Int,
    name: Option(String),
  )
}

pub type Connection {
  Connection(
    subject: Subject(Message),
    pid: Pid,
    server_properties: Table,
    channel_max: Int,
    frame_max: Int,
    heartbeat: Int,
    call_timeout: Int,
  )
}

/// `generation` tells a closed channel's handle apart from a newer channel
/// that reused its id.
pub type Channel {
  Channel(connection: Connection, id: Int, generation: Int)
}

pub type Reply {
  MethodReply(Method)
  GetReply(Method, Properties, BitArray)
}

/// Bookkeeping to apply once a method completes.
pub type Hook {
  NoHook
  RegisterConsumer(Subject(ConsumerMessage))
  RemoveConsumer
  EnableConfirms
}

pub opaque type Message {
  Attach(Connection)
  FromSocket(socket.SocketEvent)
  Tick
  ForceClose
  ConsumerOwnerDown(process.Down)
  LinkedExit(process.ExitMessage)
  GiveAway(to: Pid, reply: Subject(Result(Nil, AmqpError)))
  OpenChannel(reply: Subject(Result(Channel, AmqpError)))
  Call(
    channel: Channel,
    method: Method,
    hook: Hook,
    reply: Subject(Result(Reply, AmqpError)),
  )
  Cast(
    channel: Channel,
    method: Method,
    hook: Hook,
    reply: Subject(Result(Nil, AmqpError)),
  )
  Publish(
    channel: Channel,
    method: Method,
    properties: Properties,
    body: BitArray,
    reply: Subject(Result(Int, AmqpError)),
  )
  SetReturnListener(
    channel: Channel,
    listener: Subject(event.Returned),
    reply: Subject(Result(Nil, AmqpError)),
  )
  AddConfirmListener(
    channel: Channel,
    listener: Subject(event.Confirm),
    reply: Subject(Result(Nil, AmqpError)),
  )
  WaitForConfirms(channel: Channel, reply: Subject(Result(Nil, AmqpError)))
  AddBlockedListener(listener: Subject(event.Blocked))
  UpdateSecret(
    secret: String,
    reason: String,
    reply: Subject(Result(Nil, AmqpError)),
  )
  CloseConnection(reply: Subject(Result(Nil, AmqpError)))
}

type Pending {
  PendingOpen(channel: Channel, reply: Subject(Result(Channel, AmqpError)))
  PendingCall(
    sent: Method,
    hook: Hook,
    reply: Subject(Result(Reply, AmqpError)),
  )
}

type Incoming {
  Incoming(
    method: Method,
    /// Set for `basic.get-ok`, whose caller is waiting for the content.
    waiting: Option(Pending),
    header: Option(#(Int, Properties)),
    chunks: List(BitArray),
    received: Int,
  )
}

type Confirms {
  Confirms(
    next: Int,
    unconfirmed: Set(Int),
    nacked: Bool,
    waiters: List(Subject(Result(Nil, AmqpError))),
    listeners: List(Subject(event.Confirm)),
  )
}

/// The owner of `subject` is monitored so its consumer can be cancelled
/// when it exits. `unacked` holds the delivery tags it has not settled yet,
/// which are handed back to the queue at that point.
type Consumer {
  Consumer(
    subject: Subject(ConsumerMessage),
    monitor: Option(process.Monitor),
    no_ack: Bool,
    unacked: Set(Int),
  )
}

type ChannelState {
  ChannelState(
    handle: Channel,
    closing: Bool,
    /// Oldest first. The broker answers synchronous methods in order.
    pending: List(Pending),
    incoming: Option(Incoming),
    consumers: Dict(String, Consumer),
    /// Tags of consumers dropped because their owner exited. Deliveries
    /// still on their way for them are rejected back to the queue.
    abandoned: Set(String),
    returns: Option(Subject(event.Returned)),
    confirms: Option(Confirms),
  )
}

type State {
  State(
    socket: Socket,
    self: Subject(Message),
    connection: Option(Connection),
    buffer: BitArray,
    frame_max: Int,
    channel_max: Int,
    heartbeat: Int,
    last_received: Int,
    channels: Dict(Int, ChannelState),
    generation: Int,
    blocked_listeners: List(Subject(event.Blocked)),
    secret_waiters: List(Subject(Result(Nil, AmqpError))),
    /// Callers of `close`, non-empty once connection.close has been sent.
    closing: List(Subject(Result(Nil, AmqpError))),
    close_timeout: Int,
    /// The process that opened the connection.
    owner: Pid,
  )
}

/// Like `process.send`, except that a named subject whose name is not
/// registered right now loses the message instead of crashing the sender.
/// The connection process must survive a consumer that is between restarts.
@external(erlang, "gamqp_ffi", "notify")
fn notify(subject: Subject(a), message: a) -> Nil

// Opening ---------------------------------------------------------------------

type Tuned {
  Tuned(
    server_properties: Table,
    channel_max: Int,
    frame_max: Int,
    heartbeat: Int,
  )
}

pub fn open(settings: Settings) -> Result(Connection, AmqpError) {
  let deadline = socket.now() + settings.connection_timeout
  use sock <- result.try(
    socket.connect(
      settings.host,
      settings.port,
      settings.tls,
      settings.connection_timeout,
    )
    |> result.map_error(ConnectionFailed),
  )
  case handshake(sock, settings, deadline) {
    Error(e) -> {
      socket.close(sock)
      Error(e)
    }
    Ok(#(tuned, leftover)) ->
      case start(sock, settings, tuned, leftover) {
        Ok(conn) -> Ok(conn)
        Error(e) -> {
          socket.close(sock)
          Error(e)
        }
      }
  }
}

fn start(
  sock: Socket,
  settings: Settings,
  tuned: Tuned,
  leftover: BitArray,
) -> Result(Connection, AmqpError) {
  let owner = process.self()
  let started =
    actor.new_with_initialiser(1000, fn(subject) {
      // Exits are trapped so the owner going away, crash or not, closes the
      // connection cleanly instead of killing or leaking this process.
      process.trap_exits(True)
      let state =
        State(
          socket: sock,
          self: subject,
          connection: None,
          buffer: leftover,
          frame_max: tuned.frame_max,
          channel_max: tuned.channel_max,
          heartbeat: tuned.heartbeat,
          last_received: socket.now(),
          channels: dict.new(),
          generation: 0,
          blocked_listeners: [],
          secret_waiters: [],
          closing: [],
          close_timeout: settings.call_timeout,
          owner:,
        )
      let selector =
        process.new_selector()
        |> process.select(subject)
        |> select_socket("tcp", 2)
        |> select_socket("ssl", 2)
        |> select_socket("tcp_closed", 1)
        |> select_socket("ssl_closed", 1)
        |> select_socket("tcp_error", 2)
        |> select_socket("ssl_error", 2)
        |> process.select_monitors(ConsumerOwnerDown)
        |> process.select_trapped_exits(LinkedExit)
      actor.initialised(state)
      |> actor.selecting(selector)
      |> actor.returning(subject)
      |> Ok
    })
    |> actor.on_message(handle)
    |> actor.start
  case started {
    Error(_) ->
      Error(ConnectionFailed("could not start the connection process"))
    Ok(actor.Started(pid:, data: subject)) -> {
      let conn =
        Connection(
          subject:,
          pid:,
          server_properties: tuned.server_properties,
          channel_max: tuned.channel_max,
          frame_max: tuned.frame_max,
          heartbeat: tuned.heartbeat,
          call_timeout: settings.call_timeout,
        )
      case socket.set_owner(sock, pid) {
        Ok(Nil) -> {
          notify(subject, Attach(conn))
          Ok(conn)
        }
        Error(reason) -> {
          process.unlink(pid)
          process.kill(pid)
          Error(ConnectionFailed(reason))
        }
      }
    }
  }
}

fn select_socket(
  selector: process.Selector(Message),
  tag: String,
  fields: Int,
) -> process.Selector(Message) {
  process.select_record(selector, atom.create(tag), fields, fn(msg) {
    FromSocket(socket.classify(msg))
  })
}

fn handshake(
  sock: Socket,
  settings: Settings,
  deadline: Int,
) -> Result(#(Tuned, BitArray), AmqpError) {
  use _ <- result.try(
    socket.send(sock, frame.protocol_header)
    |> result.map_error(ConnectionFailed),
  )
  use #(start, buffer) <- result.try(read_method(sock, <<>>, deadline, False))
  use #(server_properties, mechanisms) <- result.try(case start {
    method.ConnectionStart(0, 9, props, mechanisms, _) ->
      Ok(#(props, mechanisms))
    method.ConnectionStart(..) -> Error(ProtocolMismatch)
    other -> unexpected(other)
  })

  let name = mechanism_name(settings.mechanism)
  let offered =
    bit_array.to_string(mechanisms)
    |> result.unwrap("")
    |> string.split(" ")
  use _ <- result.try(case list.contains(offered, name) {
    True -> Ok(Nil)
    False ->
      Error(AuthenticationFailed(
        "the broker does not offer "
        <> name
        <> ", only: "
        <> string.join(offered, " "),
      ))
  })
  use response <- result.try(credentials(settings))
  use _ <- result.try(send_handshake(
    sock,
    method.ConnectionStartOk(
      client_properties(settings.name),
      name,
      response,
      "en_US",
    ),
  ))

  use #(tune, buffer) <- result.try(read_method(sock, buffer, deadline, True))
  use #(channel_max, frame_max, heartbeat) <- result.try(case tune {
    method.ConnectionTune(c, f, h) ->
      Ok(#(
        negotiate(settings.channel_max, c),
        negotiate(settings.frame_max, f),
        negotiate(settings.heartbeat, h),
      ))
    method.ConnectionSecure(..) ->
      Error(AuthenticationFailed("challenge-response auth is not supported"))
    method.ConnectionClose(403, text, _, _) -> Error(AuthenticationFailed(text))
    method.ConnectionClose(code, text, _, _) -> {
      let _ = send_handshake(sock, method.ConnectionCloseOk)
      Error(ConnectionClosed(code, text))
    }
    other -> unexpected(other)
  })
  use _ <- result.try(send_handshake(
    sock,
    method.ConnectionTuneOk(channel_max, frame_max, heartbeat),
  ))
  use _ <- result.try(send_handshake(
    sock,
    method.ConnectionOpen(settings.virtual_host),
  ))

  use #(opened, buffer) <- result.try(read_method(sock, buffer, deadline, False))
  case opened {
    method.ConnectionOpenOk -> {
      let channel_max = case channel_max {
        0 -> 65_535
        n -> n
      }
      Ok(#(Tuned(server_properties, channel_max, frame_max, heartbeat), buffer))
    }
    method.ConnectionClose(code, text, _, _) -> {
      let _ = send_handshake(sock, method.ConnectionCloseOk)
      Error(ConnectionClosed(code, text))
    }
    other -> unexpected(other)
  }
}

fn unexpected(m: Method) -> Result(a, AmqpError) {
  let #(class_id, method_id) = method.id(m)
  Error(ProtocolError(
    "unexpected method "
    <> int.to_string(class_id)
    <> "."
    <> int.to_string(method_id)
    <> " during the handshake",
  ))
}

/// Zero means "no limit" on either side, otherwise the lower value wins.
fn negotiate(client: Int, server: Int) -> Int {
  case client, server {
    0, n | n, 0 -> n
    a, b -> int.min(a, b)
  }
}

fn mechanism_name(mechanism: Mechanism) -> String {
  case mechanism {
    Plain -> "PLAIN"
    AmqPlain -> "AMQPLAIN"
    External -> "EXTERNAL"
  }
}

fn credentials(settings: Settings) -> Result(BitArray, AmqpError) {
  case settings.mechanism {
    Plain -> Ok(<<0, settings.username:utf8, 0, settings.password:utf8>>)
    AmqPlain ->
      codec.table_entries([
        #("LOGIN", table.LongString(settings.username)),
        #("PASSWORD", table.LongString(settings.password)),
      ])
      |> result.map_error(InvalidArgument)
    External -> Ok(<<>>)
  }
}

fn client_properties(name: Option(String)) -> Table {
  let capabilities = [
    #("publisher_confirms", table.Bool(True)),
    #("exchange_exchange_bindings", table.Bool(True)),
    #("basic.nack", table.Bool(True)),
    #("consumer_cancel_notify", table.Bool(True)),
    #("connection.blocked", table.Bool(True)),
    #("authentication_failure_close", table.Bool(True)),
    #("per_consumer_qos", table.Bool(True)),
  ]
  let props = [
    #("product", table.LongString("gamqp")),
    #("version", table.LongString(gamqp.version)),
    #("platform", table.LongString("Gleam on Erlang/OTP")),
    #("information", table.LongString("https://github.com/defgenx/gamqp")),
    #("capabilities", table.Table(capabilities)),
  ]
  case name {
    Some(name) ->
      list.append(props, [#("connection_name", table.LongString(name))])
    None -> props
  }
}

fn send_handshake(sock: Socket, m: Method) -> Result(Nil, AmqpError) {
  use bytes <- result.try(
    frame.encode(frame.MethodFrame(0, m)) |> result.map_error(InvalidArgument),
  )
  socket.send(sock, bytes) |> result.map_error(ConnectionLost)
}

/// Reads the next method on channel 0, skipping heartbeats. `authenticating`
/// is set while the broker is checking credentials: older brokers just drop
/// the socket when they are wrong.
fn read_method(
  sock: Socket,
  buffer: BitArray,
  deadline: Int,
  authenticating: Bool,
) -> Result(#(Method, BitArray), AmqpError) {
  case frame.decode(buffer) {
    Ok(#(frame.MethodFrame(0, m), rest)) -> Ok(#(m, rest))
    Ok(#(frame.Heartbeat, rest)) ->
      read_method(sock, rest, deadline, authenticating)
    Ok(#(_, _)) -> Error(ProtocolError("unexpected frame during the handshake"))
    Error(frame.ProtocolHeader) -> Error(ProtocolMismatch)
    Error(frame.Malformed(reason)) -> Error(ProtocolError(reason))
    Error(frame.Incomplete) -> {
      let remaining = deadline - socket.now()
      use <- bool.guard(remaining <= 0, Error(Timeout))
      case socket.receive(sock, remaining) {
        Ok(data) ->
          read_method(
            sock,
            <<buffer:bits, data:bits>>,
            deadline,
            authenticating,
          )
        Error("timeout") -> Error(Timeout)
        Error(_) if authenticating ->
          Error(AuthenticationFailed("the broker closed the connection"))
        Error(reason) -> Error(ConnectionLost(reason))
      }
    }
  }
}

// Calls from client processes ----------------------------------------------------

/// Sends a request and waits for the reply, or fails if the connection
/// process exits first.
fn request(
  conn: Connection,
  timeout: Int,
  make: fn(Subject(Result(a, AmqpError))) -> Message,
) -> Result(a, AmqpError) {
  let reply = process.new_subject()
  let monitor = process.monitor(conn.pid)
  notify(conn.subject, make(reply))
  let selector =
    process.new_selector()
    |> process.select(reply)
    |> process.select_specific_monitor(monitor, fn(_) { Error(NotOpen) })
  let result = process.selector_receive(selector, timeout)
  process.demonitor_process(monitor)
  case result {
    Ok(r) -> r
    Error(Nil) -> Error(Timeout)
  }
}

pub fn open_channel(conn: Connection) -> Result(Channel, AmqpError) {
  request(conn, conn.call_timeout, OpenChannel)
}

pub fn call(
  channel: Channel,
  m: Method,
  hook: Hook,
) -> Result(Reply, AmqpError) {
  let conn = channel.connection
  request(conn, conn.call_timeout, Call(channel, m, hook, _))
}

pub fn cast(channel: Channel, m: Method, hook: Hook) -> Result(Nil, AmqpError) {
  let conn = channel.connection
  request(conn, conn.call_timeout, Cast(channel, m, hook, _))
}

pub fn publish(
  channel: Channel,
  m: Method,
  properties: Properties,
  body: BitArray,
) -> Result(Int, AmqpError) {
  let conn = channel.connection
  request(conn, conn.call_timeout, Publish(channel, m, properties, body, _))
}

pub fn set_return_listener(
  channel: Channel,
  listener: Subject(event.Returned),
) -> Result(Nil, AmqpError) {
  let conn = channel.connection
  request(conn, conn.call_timeout, SetReturnListener(channel, listener, _))
}

pub fn add_confirm_listener(
  channel: Channel,
  listener: Subject(event.Confirm),
) -> Result(Nil, AmqpError) {
  let conn = channel.connection
  request(conn, conn.call_timeout, AddConfirmListener(channel, listener, _))
}

pub fn wait_for_confirms(
  channel: Channel,
  timeout: Int,
) -> Result(Nil, AmqpError) {
  request(channel.connection, timeout, WaitForConfirms(channel, _))
}

pub fn add_blocked_listener(
  conn: Connection,
  listener: Subject(event.Blocked),
) -> Nil {
  notify(conn.subject, AddBlockedListener(listener))
}

pub fn update_secret(
  conn: Connection,
  secret: String,
  reason: String,
) -> Result(Nil, AmqpError) {
  request(conn, conn.call_timeout, UpdateSecret(secret, reason, _))
}

pub fn give_away(conn: Connection, to: Pid) -> Result(Nil, AmqpError) {
  request(conn, conn.call_timeout, GiveAway(to, _))
}

pub fn close(conn: Connection) -> Result(Nil, AmqpError) {
  // The connection process gives up on close-ok after call_timeout.
  case request(conn, conn.call_timeout + 5000, CloseConnection) {
    // Already gone is as good as closed.
    Error(NotOpen) -> Ok(Nil)
    other -> other
  }
}

// The connection process ----------------------------------------------------------

/// What handling one frame or request leads to.
type Step {
  Continue(State)
  Shutdown(State, AmqpError)
}

fn handle(state: State, msg: Message) -> actor.Next(State, Message) {
  case msg {
    Attach(conn) -> {
      let state = State(..state, connection: Some(conn))
      schedule_tick(state)
      receive_more(drain(state))
    }

    FromSocket(socket.SocketData(data)) ->
      State(
        ..state,
        buffer: <<state.buffer:bits, data:bits>>,
        last_received: socket.now(),
      )
      |> drain
      |> receive_more

    FromSocket(socket.SocketClosed) ->
      shutdown(state, ConnectionLost("the broker closed the socket"))
    FromSocket(socket.SocketFailed(reason)) ->
      shutdown(state, ConnectionLost(reason))
    FromSocket(socket.NotSocket) -> actor.continue(state)

    Tick -> {
      let silence = socket.now() - state.last_received
      case silence > state.heartbeat * 2000 {
        True ->
          shutdown(state, ConnectionLost("missed heartbeats from the broker"))
        False -> {
          let _ = write(state, [frame.Heartbeat])
          schedule_tick(state)
          actor.continue(state)
        }
      }
    }

    ForceClose -> shutdown(state, NotOpen)

    ConsumerOwnerDown(process.ProcessDown(monitor:, ..)) ->
      actor.continue(consumer_owner_down(state, monitor))
    ConsumerOwnerDown(process.PortDown(..)) -> actor.continue(state)

    // The owner exiting for any reason, or anyone else asking this process
    // to exit, closes the connection.
    LinkedExit(exit) ->
      case exit.pid == state.owner || exit.reason != process.Normal {
        False -> actor.continue(state)
        True -> {
          let _ =
            write(state, [
              frame.MethodFrame(
                0,
                method.ConnectionClose(200, "Client exited", 0, 0),
              ),
            ])
          shutdown(state, NotOpen)
        }
      }

    // Link the new owner before letting go of the old one, so there is no
    // moment without an owner. A dead `to` answers the link with an exit
    // message, which closes the connection like any owner exit.
    GiveAway(to, reply) -> {
      process.link(to)
      process.unlink(state.owner)
      notify(reply, Ok(Nil))
      actor.continue(State(..state, owner: to))
    }

    CloseConnection(reply) -> {
      case state.closing {
        [] -> {
          let _ =
            write(state, [
              frame.MethodFrame(0, method.ConnectionClose(200, "Goodbye", 0, 0)),
            ])
          process.send_after(state.self, state.close_timeout, ForceClose)
          Nil
        }
        _ -> Nil
      }
      actor.continue(State(..state, closing: [reply, ..state.closing]))
    }

    _ if state.closing != [] -> {
      reply_not_open(msg)
      actor.continue(state)
    }

    OpenChannel(reply) -> open_channel_now(state, reply)
    Call(channel, m, hook, reply) -> call_now(state, channel, m, hook, reply)
    Cast(channel, m, hook, reply) -> cast_now(state, channel, m, hook, reply)
    Publish(channel, m, props, body, reply) ->
      publish_now(state, channel, m, props, body, reply)

    SetReturnListener(channel, listener, reply) ->
      with_channel(state, channel, reply, fn(cs) {
        notify(reply, Ok(Nil))
        Continue(put_channel(state, ChannelState(..cs, returns: Some(listener))))
      })

    AddConfirmListener(channel, listener, reply) ->
      with_channel(state, channel, reply, fn(cs) {
        case cs.confirms {
          None -> {
            notify(
              reply,
              Error(InvalidArgument("the channel is not in confirm mode")),
            )
            Continue(state)
          }
          Some(c) -> {
            notify(reply, Ok(Nil))
            let c = Confirms(..c, listeners: [listener, ..c.listeners])
            Continue(put_channel(state, ChannelState(..cs, confirms: Some(c))))
          }
        }
      })

    WaitForConfirms(channel, reply) ->
      with_channel(state, channel, reply, fn(cs) {
        case cs.confirms {
          None -> {
            notify(
              reply,
              Error(InvalidArgument("the channel is not in confirm mode")),
            )
            Continue(state)
          }
          Some(c) -> {
            let c = Confirms(..c, waiters: [reply, ..c.waiters])
            Continue(put_channel(
              state,
              ChannelState(..cs, confirms: Some(settle(c))),
            ))
          }
        }
      })

    AddBlockedListener(listener) ->
      actor.continue(
        State(..state, blocked_listeners: [listener, ..state.blocked_listeners]),
      )

    UpdateSecret(secret, reason, reply) ->
      case
        write(state, [
          frame.MethodFrame(
            0,
            method.ConnectionUpdateSecret(<<secret:utf8>>, reason),
          ),
        ])
      {
        Ok(Nil) ->
          actor.continue(
            State(
              ..state,
              secret_waiters: list.append(state.secret_waiters, [reply]),
            ),
          )
        Error(e) -> {
          notify(reply, Error(e))
          actor.continue(state)
        }
      }
  }
}

fn receive_more(step: Step) -> actor.Next(State, Message) {
  case step {
    Shutdown(state, error) -> shutdown(state, error)
    Continue(state) ->
      case socket.activate(state.socket) {
        Ok(Nil) -> actor.continue(state)
        Error(reason) -> shutdown(state, ConnectionLost(reason))
      }
  }
}

fn schedule_tick(state: State) -> Nil {
  case state.heartbeat {
    0 -> Nil
    seconds -> {
      process.send_after(state.self, seconds * 500, Tick)
      Nil
    }
  }
}

fn reply_not_open(msg: Message) -> Nil {
  case msg {
    OpenChannel(reply) -> notify(reply, Error(NotOpen))
    Call(reply:, ..) -> notify(reply, Error(NotOpen))
    Cast(reply:, ..) -> notify(reply, Error(NotOpen))
    Publish(reply:, ..) -> notify(reply, Error(NotOpen))
    SetReturnListener(reply:, ..) -> notify(reply, Error(NotOpen))
    AddConfirmListener(reply:, ..) -> notify(reply, Error(NotOpen))
    WaitForConfirms(reply:, ..) -> notify(reply, Error(NotOpen))
    UpdateSecret(reply:, ..) -> notify(reply, Error(NotOpen))
    _ -> Nil
  }
}

/// Fails everything still waiting, tells consumers they are gone, and stops.
fn shutdown(state: State, error: AmqpError) -> actor.Next(State, Message) {
  dict.each(state.channels, fn(_, cs) { fail_channel(cs, error) })
  list.each(state.secret_waiters, notify(_, Error(error)))
  list.each(state.closing, notify(_, Ok(Nil)))
  socket.close(state.socket)
  actor.stop()
}

fn fail_channel(cs: ChannelState, error: AmqpError) -> Nil {
  list.each(cs.pending, fail_pending(_, error))
  case cs.incoming {
    Some(Incoming(waiting: Some(p), ..)) -> fail_pending(p, error)
    _ -> Nil
  }
  dict.each(cs.consumers, fn(tag, consumer) {
    demonitor(consumer)
    notify(consumer.subject, event.Cancelled(tag))
  })
  case cs.confirms {
    Some(c) -> list.each(c.waiters, notify(_, Error(error)))
    None -> Nil
  }
}

fn fail_pending(p: Pending, error: AmqpError) -> Nil {
  case p {
    PendingOpen(reply:, ..) -> notify(reply, Error(error))
    PendingCall(reply:, ..) -> notify(reply, Error(error))
  }
}

fn write(state: State, frames: List(Frame)) -> Result(Nil, AmqpError) {
  use bytes <- result.try(
    list.try_map(frames, frame.encode)
    |> result.map_error(InvalidArgument),
  )
  socket.send(state.socket, bit_array.concat(bytes))
  |> result.map_error(ConnectionLost)
}

fn put_channel(state: State, cs: ChannelState) -> State {
  State(..state, channels: dict.insert(state.channels, cs.handle.id, cs))
}

fn drop_channel(state: State, id: Int) -> State {
  State(..state, channels: dict.delete(state.channels, id))
}

/// Runs `f` on the live state of `channel`, replying `NotOpen` when the
/// channel is closed, closing, or its id now belongs to another channel.
fn with_channel(
  state: State,
  channel: Channel,
  reply: Subject(Result(a, AmqpError)),
  f: fn(ChannelState) -> Step,
) -> actor.Next(State, Message) {
  case dict.get(state.channels, channel.id) {
    Ok(cs) if cs.handle.generation == channel.generation && !cs.closing ->
      case f(cs) {
        Continue(state) -> actor.continue(state)
        Shutdown(state, error) -> shutdown(state, error)
      }
    _ -> {
      notify(reply, Error(NotOpen))
      actor.continue(state)
    }
  }
}

fn open_channel_now(
  state: State,
  reply: Subject(Result(Channel, AmqpError)),
) -> actor.Next(State, Message) {
  let assert Some(conn) = state.connection
  case free_channel_id(state, 1) {
    Error(Nil) -> {
      notify(reply, Error(NoChannelAvailable))
      actor.continue(state)
    }
    Ok(id) -> {
      let handle = Channel(conn, id, state.generation + 1)
      case write(state, [frame.MethodFrame(id, method.ChannelOpen)]) {
        Error(e) -> {
          notify(reply, Error(e))
          actor.continue(state)
        }
        Ok(Nil) -> {
          let cs =
            ChannelState(
              handle:,
              closing: False,
              pending: [PendingOpen(handle, reply)],
              incoming: None,
              consumers: dict.new(),
              abandoned: set.new(),
              returns: None,
              confirms: None,
            )
          actor.continue(put_channel(
            State(..state, generation: state.generation + 1),
            cs,
          ))
        }
      }
    }
  }
}

fn free_channel_id(state: State, id: Int) -> Result(Int, Nil) {
  case id > state.channel_max, dict.has_key(state.channels, id) {
    True, _ -> Error(Nil)
    False, True -> free_channel_id(state, id + 1)
    False, False -> Ok(id)
  }
}

fn call_now(
  state: State,
  channel: Channel,
  m: Method,
  hook: Hook,
  reply: Subject(Result(Reply, AmqpError)),
) -> actor.Next(State, Message) {
  use cs <- with_channel(state, channel, reply)
  case write(state, [frame.MethodFrame(channel.id, m)]) {
    Error(e) -> {
      notify(reply, Error(e))
      Continue(state)
    }
    Ok(Nil) -> {
      let closing = case m {
        method.ChannelClose(..) -> True
        _ -> False
      }
      // The broker numbers publishes from the moment it reads confirm.select,
      // so start counting now and not when select-ok comes back.
      let #(cs, hook) = case hook {
        EnableConfirms -> #(apply_hook(cs, hook, m, None), NoHook)
        _ -> #(cs, hook)
      }
      let pending = list.append(cs.pending, [PendingCall(m, hook, reply)])
      Continue(put_channel(state, ChannelState(..cs, closing:, pending:)))
    }
  }
}

fn cast_now(
  state: State,
  channel: Channel,
  m: Method,
  hook: Hook,
  reply: Subject(Result(Nil, AmqpError)),
) -> actor.Next(State, Message) {
  use cs <- with_channel(state, channel, reply)
  case write(state, [frame.MethodFrame(channel.id, m)]) {
    Error(e) -> {
      notify(reply, Error(e))
      Continue(state)
    }
    Ok(Nil) -> {
      notify(reply, Ok(Nil))
      Continue(put_channel(state, apply_hook(settled(cs, m), hook, m, None)))
    }
  }
}

fn publish_now(
  state: State,
  channel: Channel,
  m: Method,
  props: Properties,
  body: BitArray,
  reply: Subject(Result(Int, AmqpError)),
) -> actor.Next(State, Message) {
  use cs <- with_channel(state, channel, reply)
  let frames = frame.content(channel.id, m, props, body, state.frame_max)
  case write(state, frames) {
    Error(e) -> {
      notify(reply, Error(e))
      Continue(state)
    }
    Ok(Nil) ->
      case cs.confirms {
        None -> {
          notify(reply, Ok(0))
          Continue(state)
        }
        Some(c) -> {
          notify(reply, Ok(c.next))
          let c =
            Confirms(
              ..c,
              next: c.next + 1,
              unconfirmed: set.insert(c.unconfirmed, c.next),
            )
          Continue(put_channel(state, ChannelState(..cs, confirms: Some(c))))
        }
      }
  }
}

/// Forgets the deliveries an ack, nack or reject settles.
fn settled(cs: ChannelState, m: Method) -> ChannelState {
  let keep = case m {
    method.BasicAck(tag, True) | method.BasicNack(tag, True, _) ->
      Some(fn(t) { t > tag })
    method.BasicAck(tag, False)
    | method.BasicNack(tag, False, _)
    | method.BasicReject(tag, _) -> Some(fn(t) { t != tag })
    _ -> None
  }
  case keep {
    None -> cs
    Some(keep) ->
      ChannelState(
        ..cs,
        consumers: dict.map_values(cs.consumers, fn(_, consumer) {
          case set.is_empty(consumer.unacked) {
            True -> consumer
            False ->
              Consumer(..consumer, unacked: set.filter(consumer.unacked, keep))
          }
        }),
      )
  }
}

/// `reply` is the broker's answer, or `None` for a nowait method.
fn apply_hook(
  cs: ChannelState,
  hook: Hook,
  sent: Method,
  reply: Option(Method),
) -> ChannelState {
  case hook, sent, reply {
    RegisterConsumer(subject), _, Some(method.BasicConsumeOk(tag))
    | RegisterConsumer(subject),
      method.BasicConsume(consumer_tag: tag, ..),
      None
    -> {
      // A named subject outlives the process holding the name (that is its
      // point), so only a subject tied to one pid is monitored.
      let monitor = case socket.subject_pid(subject) {
        Ok(pid) -> Some(process.monitor(pid))
        Error(Nil) -> None
      }
      let no_ack = case sent {
        method.BasicConsume(no_ack:, ..) -> no_ack
        _ -> False
      }
      let consumer = Consumer(subject:, monitor:, no_ack:, unacked: set.new())
      ChannelState(
        ..cs,
        consumers: dict.insert(cs.consumers, tag, consumer),
        abandoned: set.delete(cs.abandoned, tag),
      )
    }
    RemoveConsumer, method.BasicCancel(consumer_tag: tag, ..), _ ->
      remove_consumer(cs, tag)
    EnableConfirms, _, _ ->
      case cs.confirms {
        Some(_) -> cs
        None ->
          ChannelState(
            ..cs,
            confirms: Some(
              Confirms(
                next: 1,
                unconfirmed: set.new(),
                nacked: False,
                waiters: [],
                listeners: [],
              ),
            ),
          )
      }
    _, _, _ -> cs
  }
}

fn remove_consumer(cs: ChannelState, tag: String) -> ChannelState {
  case dict.get(cs.consumers, tag) {
    Ok(consumer) -> {
      demonitor(consumer)
      notify(consumer.subject, event.Cancelled(tag))
      ChannelState(..cs, consumers: dict.delete(cs.consumers, tag))
    }
    Error(Nil) -> cs
  }
}

fn demonitor(consumer: Consumer) -> Nil {
  case consumer.monitor {
    Some(monitor) -> process.demonitor_process(monitor)
    None -> Nil
  }
}

/// Nobody is left to receive or ack the deliveries: stop the broker sending
/// more and give back what the consumer had not settled.
fn consumer_owner_down(state: State, monitor: process.Monitor) -> State {
  let found =
    dict.fold(state.channels, None, fn(found, _, cs) {
      case found {
        Some(_) -> found
        None ->
          dict.fold(cs.consumers, None, fn(found, tag, consumer) {
            case consumer.monitor == Some(monitor) {
              True -> Some(#(cs, tag, consumer))
              False -> found
            }
          })
      }
    })
  case found {
    None -> state
    Some(#(cs, tag, consumer)) -> {
      let id = cs.handle.id
      let rejects =
        set.to_list(consumer.unacked)
        |> list.map(fn(delivery_tag) {
          frame.MethodFrame(id, method.BasicReject(delivery_tag, True))
        })
      // Nothing may follow our channel.close on that channel, and closing
      // it requeues everything anyway.
      let _ = case cs.closing {
        True -> Ok(Nil)
        False ->
          write(state, [
            frame.MethodFrame(id, method.BasicCancel(tag, True)),
            ..rejects
          ])
      }
      let abandoned = case consumer.no_ack {
        True -> cs.abandoned
        False -> set.insert(cs.abandoned, tag)
      }
      put_channel(
        state,
        ChannelState(
          ..cs,
          consumers: dict.delete(cs.consumers, tag),
          abandoned:,
        ),
      )
    }
  }
}

// Frames from the broker --------------------------------------------------------------

fn drain(state: State) -> Step {
  case frame.decode(state.buffer) {
    Error(frame.Incomplete) -> Continue(state)
    Error(frame.ProtocolHeader) ->
      protocol_violation(state, 501, "unexpected protocol header")
    Error(frame.Malformed(reason)) -> protocol_violation(state, 501, reason)
    Ok(#(f, rest)) ->
      case handle_frame(State(..state, buffer: rest), f) {
        Continue(state) -> drain(state)
        stop -> stop
      }
  }
}

fn protocol_violation(state: State, code: Int, reason: String) -> Step {
  let _ =
    write(state, [
      frame.MethodFrame(0, method.ConnectionClose(code, reason, 0, 0)),
    ])
  Shutdown(state, ProtocolError(reason))
}

fn handle_frame(state: State, f: Frame) -> Step {
  case f {
    frame.Heartbeat -> Continue(state)
    frame.MethodFrame(0, m) -> connection_method(state, m)
    frame.MethodFrame(id, m) ->
      on_channel(state, id, fn(state, cs) { channel_method(state, cs, m) })
    frame.HeaderFrame(id, _, size, props) ->
      on_open_channel(state, id, fn(state, cs) {
        content_header(state, cs, size, props)
      })
    frame.BodyFrame(id, payload) ->
      on_open_channel(state, id, fn(state, cs) {
        content_body(state, cs, payload)
      })
  }
}

/// Frames for unknown channels are dropped: they belong to a channel that
/// was just closed.
fn on_channel(
  state: State,
  id: Int,
  f: fn(State, ChannelState) -> Step,
) -> Step {
  case dict.get(state.channels, id) {
    Ok(cs) -> f(state, cs)
    Error(Nil) -> Continue(state)
  }
}

/// Content for a closing channel is dropped along with the method that
/// announced it.
fn on_open_channel(
  state: State,
  id: Int,
  f: fn(State, ChannelState) -> Step,
) -> Step {
  use state, cs <- on_channel(state, id)
  case cs.closing {
    True -> Continue(state)
    False -> f(state, cs)
  }
}

fn connection_method(state: State, m: Method) -> Step {
  case m {
    method.ConnectionClose(code, text, _, _) -> {
      let _ = write(state, [frame.MethodFrame(0, method.ConnectionCloseOk)])
      Shutdown(state, ConnectionClosed(code, text))
    }
    method.ConnectionCloseOk -> Shutdown(state, NotOpen)
    _ if state.closing != [] -> Continue(state)
    method.ConnectionBlocked(reason) -> {
      list.each(state.blocked_listeners, notify(_, event.Blocked(reason)))
      Continue(state)
    }
    method.ConnectionUnblocked -> {
      list.each(state.blocked_listeners, notify(_, event.Unblocked))
      Continue(state)
    }
    method.ConnectionUpdateSecretOk ->
      case state.secret_waiters {
        [first, ..rest] -> {
          notify(first, Ok(Nil))
          Continue(State(..state, secret_waiters: rest))
        }
        [] -> Continue(state)
      }
    _ -> protocol_violation(state, 503, "unexpected method on channel 0")
  }
}

fn channel_method(state: State, cs: ChannelState, m: Method) -> Step {
  let id = cs.handle.id
  case m, cs.closing {
    method.ChannelCloseOk, True -> {
      finish_close(cs)
      Continue(drop_channel(state, id))
    }
    method.ChannelClose(..), True -> {
      let _ = write(state, [frame.MethodFrame(id, method.ChannelCloseOk)])
      finish_close(cs)
      Continue(drop_channel(state, id))
    }
    _, True -> reply_while_closing(state, cs, m)

    method.ChannelClose(code, text, _, _), False -> {
      let _ = write(state, [frame.MethodFrame(id, method.ChannelCloseOk)])
      fail_channel(cs, core.ChannelClosed(code, text))
      Continue(drop_channel(state, id))
    }
    method.ChannelFlow(active), False -> {
      let _ =
        write(state, [frame.MethodFrame(id, method.ChannelFlowOk(active))])
      Continue(state)
    }
    method.BasicDeliver(..), False | method.BasicReturn(..), False ->
      start_content(state, cs, m, None)
    method.BasicGetOk(..), False ->
      case cs.pending {
        [p, ..rest] ->
          start_content(state, ChannelState(..cs, pending: rest), m, Some(p))
        [] -> protocol_violation(state, 505, "get-ok without a pending get")
      }
    method.BasicAck(tag, multiple), False ->
      confirm(state, cs, tag, multiple, False)
    method.BasicNack(tag, multiple, _), False ->
      confirm(state, cs, tag, multiple, True)
    method.BasicCancel(tag, nowait), False -> {
      let _ = case nowait {
        True -> Ok(Nil)
        False ->
          write(state, [frame.MethodFrame(id, method.BasicCancelOk(tag))])
      }
      Continue(put_channel(state, remove_consumer(cs, tag)))
    }
    _, False ->
      case cs.pending {
        [PendingOpen(handle, reply), ..rest] -> {
          notify(reply, Ok(handle))
          Continue(put_channel(state, ChannelState(..cs, pending: rest)))
        }
        [PendingCall(sent, hook, reply), ..rest] -> {
          notify(reply, Ok(MethodReply(m)))
          let cs =
            apply_hook(ChannelState(..cs, pending: rest), hook, sent, Some(m))
          Continue(put_channel(state, cs))
        }
        [] -> Continue(state)
      }
  }
}

/// The broker still answers what was sent before our close; everything it
/// sends on its own initiative is dropped.
fn reply_while_closing(state: State, cs: ChannelState, m: Method) -> Step {
  let unsolicited = case m {
    method.BasicDeliver(..)
    | method.BasicReturn(..)
    | method.BasicAck(..)
    | method.BasicNack(..)
    | method.BasicCancel(..)
    | method.ChannelFlow(..) -> True
    _ -> False
  }
  case unsolicited, cs.pending {
    False, [PendingCall(sent: method.ChannelClose(..), ..), ..] ->
      Continue(state)
    False, [PendingCall(sent, hook, reply) as p, ..rest] -> {
      let cs = ChannelState(..cs, pending: rest)
      case m {
        // Its content is about to be dropped.
        method.BasicGetOk(..) -> {
          fail_pending(p, NotOpen)
          Continue(put_channel(state, cs))
        }
        _ -> {
          notify(reply, Ok(MethodReply(m)))
          Continue(put_channel(state, apply_hook(cs, hook, sent, Some(m))))
        }
      }
    }
    _, _ -> Continue(state)
  }
}

/// Our close completed: its caller gets `Ok`, anything queued behind it was
/// discarded by the broker.
fn finish_close(cs: ChannelState) -> Nil {
  list.each(cs.pending, fn(p) {
    case p {
      PendingCall(sent: method.ChannelClose(..), reply:, ..) ->
        notify(reply, Ok(MethodReply(method.ChannelCloseOk)))
      _ -> fail_pending(p, NotOpen)
    }
  })
  fail_channel(ChannelState(..cs, pending: []), NotOpen)
}

fn start_content(
  state: State,
  cs: ChannelState,
  m: Method,
  waiting: Option(Pending),
) -> Step {
  case cs.incoming {
    Some(_) ->
      protocol_violation(state, 505, "method arrived in the middle of content")
    None -> {
      let incoming =
        Incoming(method: m, waiting:, header: None, chunks: [], received: 0)
      Continue(put_channel(state, ChannelState(..cs, incoming: Some(incoming))))
    }
  }
}

fn content_header(
  state: State,
  cs: ChannelState,
  size: Int,
  props: Properties,
) -> Step {
  case cs.incoming {
    Some(Incoming(header: None, ..) as incoming) ->
      Incoming(..incoming, header: Some(#(size, props)))
      |> check_complete(state, cs, _)
    _ -> protocol_violation(state, 505, "unexpected content header")
  }
}

fn content_body(state: State, cs: ChannelState, payload: BitArray) -> Step {
  case cs.incoming {
    Some(Incoming(header: Some(_), ..) as incoming) ->
      Incoming(
        ..incoming,
        chunks: [payload, ..incoming.chunks],
        received: incoming.received + bit_array.byte_size(payload),
      )
      |> check_complete(state, cs, _)
    _ -> protocol_violation(state, 505, "unexpected content body")
  }
}

fn check_complete(state: State, cs: ChannelState, incoming: Incoming) -> Step {
  let assert Some(#(size, props)) = incoming.header
  case incoming.received >= size {
    False ->
      Continue(put_channel(state, ChannelState(..cs, incoming: Some(incoming))))
    True -> {
      let body = bit_array.concat(list.reverse(incoming.chunks))
      let cs = dispatch(state, cs, incoming, props, body)
      Continue(put_channel(state, ChannelState(..cs, incoming: None)))
    }
  }
}

fn dispatch(
  state: State,
  cs: ChannelState,
  incoming: Incoming,
  props: Properties,
  body: BitArray,
) -> ChannelState {
  case incoming.method, incoming.waiting {
    method.BasicDeliver(tag, delivery_tag, redelivered, exchange, key), _ ->
      case dict.get(cs.consumers, tag) {
        Ok(consumer) -> {
          notify(
            consumer.subject,
            event.Delivered(event.Delivery(
              consumer_tag: tag,
              delivery_tag:,
              redelivered:,
              exchange:,
              routing_key: key,
              properties: props,
              payload: body,
            )),
          )
          case consumer.no_ack {
            True -> cs
            False -> {
              let unacked = set.insert(consumer.unacked, delivery_tag)
              let consumer = Consumer(..consumer, unacked:)
              ChannelState(
                ..cs,
                consumers: dict.insert(cs.consumers, tag, consumer),
              )
            }
          }
        }
        Error(Nil) -> {
          // Sent before the broker saw the cancel. Give it back if its
          // consumer was dropped; after a client cancel it stays unacked
          // until the channel closes.
          case set.contains(cs.abandoned, tag) {
            True -> {
              let _ =
                write(state, [
                  frame.MethodFrame(
                    cs.handle.id,
                    method.BasicReject(delivery_tag, True),
                  ),
                ])
              Nil
            }
            False -> Nil
          }
          cs
        }
      }
    method.BasicReturn(code, text, exchange, key), _ -> {
      case cs.returns {
        Some(listener) ->
          notify(
            listener,
            event.Returned(code, text, exchange, key, props, body),
          )
        None -> Nil
      }
      cs
    }
    m, Some(PendingCall(reply:, ..)) -> {
      notify(reply, Ok(GetReply(m, props, body)))
      cs
    }
    _, _ -> cs
  }
}

fn confirm(
  state: State,
  cs: ChannelState,
  tag: Int,
  multiple: Bool,
  nack: Bool,
) -> Step {
  case cs.confirms {
    None ->
      protocol_violation(state, 505, "confirm on a channel not in confirm mode")
    Some(c) -> {
      let unconfirmed = case multiple {
        True -> set.filter(c.unconfirmed, fn(seq) { seq > tag })
        False -> set.delete(c.unconfirmed, tag)
      }
      let e = case nack {
        True -> event.Nacked(tag, multiple)
        False -> event.Acked(tag, multiple)
      }
      list.each(c.listeners, notify(_, e))
      let c = Confirms(..c, unconfirmed:, nacked: c.nacked || nack)
      Continue(put_channel(state, ChannelState(..cs, confirms: Some(settle(c)))))
    }
  }
}

/// Answers the waiters once every published message has been confirmed.
fn settle(c: Confirms) -> Confirms {
  case set.is_empty(c.unconfirmed), c.waiters {
    True, [_, ..] -> {
      let result = case c.nacked {
        True -> Error(core.Nacked)
        False -> Ok(Nil)
      }
      list.each(c.waiters, notify(_, result))
      Confirms(..c, nacked: False, waiters: [])
    }
    _, _ -> c
  }
}
