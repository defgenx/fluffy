//// Exchanges route published messages to queues and other exchanges.

import fluffy/amqp091/channel.{type Channel}
import fluffy/amqp091/core.{type AmqpError}
import fluffy/amqp091/internal/client
import fluffy/amqp091/internal/method
import fluffy/amqp091/internal/rpc
import fluffy/amqp091/table.{type Table}

pub type Kind {
  Direct
  Fanout
  Topic
  Headers
  /// A plugin exchange type such as `x-delayed-message`.
  Custom(String)
}

pub type DeclareOptions {
  DeclareOptions(
    durable: Bool,
    auto_delete: Bool,
    /// Only reachable through exchange-to-exchange bindings.
    internal: Bool,
    /// Only check that the exchange exists (404 otherwise).
    passive: Bool,
    nowait: Bool,
    arguments: Table,
  )
}

/// A durable exchange that stays when unused.
pub fn declare_options() -> DeclareOptions {
  DeclareOptions(
    durable: True,
    auto_delete: False,
    internal: False,
    passive: False,
    nowait: False,
    arguments: [],
  )
}

pub fn declare(
  channel: Channel,
  name: String,
  kind: Kind,
  options: DeclareOptions,
) -> Result(Nil, AmqpError) {
  let m =
    method.ExchangeDeclare(
      exchange: name,
      kind: kind_name(kind),
      passive: options.passive,
      durable: options.durable,
      auto_delete: options.auto_delete,
      internal: options.internal,
      nowait: options.nowait,
      arguments: options.arguments,
    )
  case rpc.send(channel, m, options.nowait, client.NoHook) {
    Ok(method.ExchangeDeclareOk) | Ok(method.ExchangeDeclare(..)) -> Ok(Nil)
    Ok(other) -> rpc.unexpected(other)
    Error(e) -> Error(e)
  }
}

/// Fails with `ChannelClosed(404, _)` when the exchange does not exist.
pub fn check(channel: Channel, name: String) -> Result(Nil, AmqpError) {
  declare(
    channel,
    name,
    Direct,
    DeclareOptions(..declare_options(), passive: True),
  )
}

pub fn delete(
  channel: Channel,
  name: String,
  if_unused if_unused: Bool,
) -> Result(Nil, AmqpError) {
  case
    rpc.send(
      channel,
      method.ExchangeDelete(name, if_unused, False),
      False,
      client.NoHook,
    )
  {
    Ok(method.ExchangeDeleteOk) -> Ok(Nil)
    Ok(other) -> rpc.unexpected(other)
    Error(e) -> Error(e)
  }
}

/// Routes messages from `source` to `destination`, a RabbitMQ extension.
pub fn bind(
  channel: Channel,
  destination destination: String,
  source source: String,
  routing_key routing_key: String,
  arguments arguments: Table,
) -> Result(Nil, AmqpError) {
  let m =
    method.ExchangeBind(destination, source, routing_key, False, arguments)
  case rpc.send(channel, m, False, client.NoHook) {
    Ok(method.ExchangeBindOk) -> Ok(Nil)
    Ok(other) -> rpc.unexpected(other)
    Error(e) -> Error(e)
  }
}

pub fn unbind(
  channel: Channel,
  destination destination: String,
  source source: String,
  routing_key routing_key: String,
  arguments arguments: Table,
) -> Result(Nil, AmqpError) {
  let m =
    method.ExchangeUnbind(destination, source, routing_key, False, arguments)
  case rpc.send(channel, m, False, client.NoHook) {
    Ok(method.ExchangeUnbindOk) -> Ok(Nil)
    Ok(other) -> rpc.unexpected(other)
    Error(e) -> Error(e)
  }
}

fn kind_name(kind: Kind) -> String {
  case kind {
    Direct -> "direct"
    Fanout -> "fanout"
    Topic -> "topic"
    Headers -> "headers"
    Custom(name) -> name
  }
}
