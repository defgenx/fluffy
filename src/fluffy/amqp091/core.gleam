//// Errors shared by every fluffy module.

pub type AmqpError {
  /// The TCP or TLS connection could not be established.
  ConnectionFailed(reason: String)
  /// The broker answered with a protocol header other than AMQP 0-9-1.
  ProtocolMismatch
  /// The broker rejected the credentials or the auth mechanism.
  AuthenticationFailed(reason: String)
  /// The broker closed the connection, e.g. 320 when it shuts down or 530
  /// for a vhost the user cannot access.
  ConnectionClosed(code: Int, text: String)
  /// The socket went away, or the broker stopped answering heartbeats.
  ConnectionLost(reason: String)
  /// The broker closed the channel, e.g. 404 when a queue does not exist or
  /// 406 when a declaration does not match the existing one.
  ChannelClosed(code: Int, text: String)
  /// The channel or connection was already closed.
  NotOpen
  /// No reply arrived within the timeout.
  Timeout
  /// Every channel id allowed by the negotiated channel-max is in use.
  NoChannelAvailable
  /// The broker nacked at least one message published since the last wait.
  Nacked
  /// A value cannot be sent, e.g. a name longer than 255 bytes.
  InvalidArgument(reason: String)
  /// The broker sent something that does not follow the protocol.
  ProtocolError(reason: String)
}
