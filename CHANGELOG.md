# Changelog

## [0.1.1](https://github.com/defgenx/gamqp/compare/v0.1.0...v0.1.1) (2026-12-02)


### Bug Fixes

* TLS check on IP hosts, busy channel close, owner exit and other robustness fixes ([#2](https://github.com/defgenx/gamqp/issues/2)) ([7ef1a09](https://github.com/defgenx/gamqp/commit/7ef1a09d1d607d8e57fb2498a6d05379d1386f5a))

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
