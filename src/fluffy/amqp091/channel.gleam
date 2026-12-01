//// Channels are lightweight sessions multiplexed over one connection. Most
//// broker errors close the channel they happened on, not the connection.

import fluffy/amqp091/core.{type AmqpError}
import fluffy/amqp091/internal/client
import fluffy/amqp091/internal/method

pub type Channel =
  client.Channel

pub fn open(connection: client.Connection) -> Result(Channel, AmqpError) {
  client.open_channel(connection)
}

pub fn close(channel: Channel) -> Result(Nil, AmqpError) {
  case
    client.call(
      channel,
      method.ChannelClose(200, "Goodbye", 0, 0),
      client.NoHook,
    )
  {
    Ok(_) | Error(core.NotOpen) -> Ok(Nil)
    Error(e) -> Error(e)
  }
}

pub fn id(channel: Channel) -> Int {
  channel.id
}

pub fn connection(channel: Channel) -> client.Connection {
  channel.connection
}
