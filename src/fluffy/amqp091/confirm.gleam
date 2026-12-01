//// Publisher confirms: the broker acknowledges each message once it has
//// taken responsibility for it (routed it, and written it to disk when it
//// is persistent and the queue durable).

import fluffy/amqp091/channel.{type Channel}
import fluffy/amqp091/core.{type AmqpError}
import fluffy/amqp091/event
import fluffy/amqp091/internal/client
import fluffy/amqp091/internal/method
import fluffy/amqp091/internal/rpc
import gleam/erlang/process.{type Subject}

/// Puts the channel in confirm mode. It cannot be turned off again, and it
/// cannot be combined with transactions.
pub fn select(channel: Channel) -> Result(Nil, AmqpError) {
  case
    rpc.send(channel, method.ConfirmSelect(False), False, client.EnableConfirms)
  {
    Ok(method.ConfirmSelectOk) -> Ok(Nil)
    Ok(other) -> rpc.unexpected(other)
    Error(e) -> Error(e)
  }
}

/// Waits until every message published so far is confirmed. Fails with
/// `Nacked` if the broker refused any of them since the previous wait.
pub fn wait(channel: Channel, timeout timeout: Int) -> Result(Nil, AmqpError) {
  client.wait_for_confirms(channel, timeout)
}

/// Also sends each ack and nack to `subject`, for publishers that track
/// sequence numbers themselves.
pub fn subscribe(
  channel: Channel,
  subject: Subject(event.Confirm),
) -> Result(Nil, AmqpError) {
  client.add_confirm_listener(channel, subject)
}
