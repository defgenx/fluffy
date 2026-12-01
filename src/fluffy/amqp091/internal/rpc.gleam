//// Shared plumbing for the public modules.

import fluffy/amqp091/core.{type AmqpError, ProtocolError}
import fluffy/amqp091/internal/client.{type Channel, type Hook}
import fluffy/amqp091/internal/method.{type Method}
import gleam/int
import gleam/result

/// Sends `m` and waits for the broker's answer, or only for it to be
/// written when `nowait` is set.
pub fn send(
  channel: Channel,
  m: Method,
  nowait: Bool,
  hook: Hook,
) -> Result(Method, AmqpError) {
  case nowait {
    True -> client.cast(channel, m, hook) |> result.replace(m)
    False ->
      case client.call(channel, m, hook) {
        Ok(client.MethodReply(reply)) -> Ok(reply)
        Ok(client.GetReply(reply, ..)) -> unexpected(reply)
        Error(e) -> Error(e)
      }
  }
}

pub fn unexpected(m: Method) -> Result(a, AmqpError) {
  let #(class_id, method_id) = method.id(m)
  Error(ProtocolError(
    "unexpected reply "
    <> int.to_string(class_id)
    <> "."
    <> int.to_string(method_id),
  ))
}
