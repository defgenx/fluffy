//// Transactions batch publishes and acks on a channel so they take effect
//// together. Publisher confirms are usually faster.

import gamqp/amqp091/channel.{type Channel}
import gamqp/amqp091/core.{type AmqpError}
import gamqp/amqp091/internal/client
import gamqp/amqp091/internal/method.{type Method}
import gamqp/amqp091/internal/rpc

pub fn select(channel: Channel) -> Result(Nil, AmqpError) {
  run(channel, method.TxSelect, method.TxSelectOk)
}

pub fn commit(channel: Channel) -> Result(Nil, AmqpError) {
  run(channel, method.TxCommit, method.TxCommitOk)
}

pub fn rollback(channel: Channel) -> Result(Nil, AmqpError) {
  run(channel, method.TxRollback, method.TxRollbackOk)
}

fn run(
  channel: Channel,
  m: Method,
  expected: Method,
) -> Result(Nil, AmqpError) {
  case rpc.send(channel, m, False, client.NoHook) {
    Ok(reply) if reply == expected -> Ok(Nil)
    Ok(other) -> rpc.unexpected(other)
    Error(e) -> Error(e)
  }
}
