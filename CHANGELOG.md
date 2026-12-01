# Changelog

## v0.1.0

First release, as a native implementation of AMQP 0-9-1 (the earlier
`amqp_client` wrapper was never published).

- Connections over TCP or TLS, configured in code or from an `amqp://` /
  `amqps://` URI, with PLAIN, AMQPLAIN and EXTERNAL authentication.
- Heartbeats, connection blocked/unblocked notifications and
  `update-secret` for expiring credentials.
- Channels, exchanges (including exchange-to-exchange bindings), queues.
- Publishing with mandatory returns, consuming to a subject, `basic.get`,
  ack/nack/reject, qos and recover.
- Publisher confirms and transactions.
