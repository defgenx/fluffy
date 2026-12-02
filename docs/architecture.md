# How gamqp works

This is the reference for `src/gamqp/amqp091/internal/`. Read it before
changing the connection process.

## Layers

| Module | Role |
|---|---|
| `internal/codec` | Primitive domains (octet, short, shortstr, longstr, packed bits...) and field tables |
| `internal/method` | The `Method` type: every 0-9-1 method with its class/method ids, encode and decode |
| `internal/frame` | Frames: method, content header (with basic properties), body, heartbeat |
| `internal/socket` + `gamqp_ffi.erl` | `gen_tcp` / `ssl` behind one API |
| `internal/client` | The connection process |
| `internal/rpc` | Helpers the public modules use to send a method and check the reply |

The public modules (`connection`, `channel`, `exchange`, `queue`, `basic`,
`confirm`, `tx`) only build `Method` values and translate replies. All
state lives in the connection process.

## Field table types

AMQP 0-9-1's spec and its brokers disagree on some field type tags. gamqp
writes RabbitMQ's tags (`s` for signed 16-bit, `l` for signed 64-bit, `x`
for byte arrays), the ones every mainstream client uses. On read it also
accepts the spec's `U` and `L`. A long string that is not valid UTF-8 is
decoded as `Bytes`.

Short strings (names, routing keys, most message properties) are plain
octets on the wire. Rejecting ones that are not UTF-8 would close the
connection, and the same message would come back on every reconnect.
Instead each byte that is not part of valid UTF-8 is decoded as the
private-use character U+F700 + byte (U+F780 to U+F7FF) and encoded back
to that byte, so a routing key or `reply_to` taken from a delivery names
the same thing when it is used to publish. A real occurrence of those
characters is escaped byte by byte, which keeps the mapping one-to-one;
the cost is that a String built by hand with one of them is sent as a raw
byte. RabbitMQ 4 passes such bytes through in message properties but
refuses them in names (queues, exchanges, routing keys) with a 501.

Integers that do not fit their field are refused with `InvalidArgument`
instead of wrapping around.

## Opening a connection

`client.open` runs in the caller's process:

1. Connect the socket in passive mode and send the protocol header.
2. Read `connection.start`. Check that the broker offers the configured
   mechanism, then answer with `start-ok`. The client properties announce
   the capabilities gamqp handles: publisher confirms, `basic.nack`,
   consumer cancel notifications, `connection.blocked`,
   `authentication_failure_close`, exchange-to-exchange bindings.
3. Read `tune` and negotiate: when either side says 0 the other side's
   value is used, otherwise the lower one. A channel-max of 0 means 65535.
4. Send `tune-ok` and `open`, and wait for `open-ok`.

Running this in the caller means every failure comes back as a specific
error: `AuthenticationFailed`, `ConnectionClosed(530, _)` for a vhost,
`ProtocolMismatch`, `Timeout`. One deadline covers the whole handshake.

Only then is the actor started. Socket ownership moves to it, and it is
sent an `Attach` message carrying the finished `Connection`, along with
any bytes read past `open-ok`. The socket switches to `{active, once}`
only on `Attach`, so no data reaches a process that does not own the
socket.

The actor is linked to the caller and traps exits. When the owner exits,
normally or not, the actor sends `connection.close` and runs the usual
shutdown, so consumers in other processes still get `Cancelled`. An exit
signal from any other process does the same unless its reason is `normal`.
`connection.give_away` moves ownership: the actor links the new owner,
then unlinks the old one. When the
broker or the network ends the connection, the actor stops normally, so
the caller does not crash.

## The connection process

The actor is the only writer on the socket, so frames from different
channels never interleave inside a content sequence.

Callers talk to it through `request`, which monitors the actor. A dead
connection gives `NotOpen` instead of a crash, and no reply in time gives
`Timeout`.

### Channels

Each channel has a `ChannelState`:

- **`pending`**: callers waiting on synchronous methods, oldest first.
  The broker answers a channel's synchronous methods in order, so each
  reply goes to the head of the queue. A `Hook` on the pending entry does
  the bookkeeping that has to happen at that moment: register the consumer
  on `consume-ok`, drop it on `cancel-ok`. Confirm tracking does not wait
  for a reply: it starts when `confirm.select` is written, because that is
  when the broker starts numbering publishes.
- **`incoming`**: the content being reassembled. `deliver`, `return` and
  `get-ok` are followed by a header frame and then body frames up to the
  size the header announced. `get-ok` pops its pending caller first and
  replies only once the body is complete.
- **`consumers`**: consumer tag to subject. Each subject gets `Cancelled`
  whenever its consumer goes away: client cancel, broker cancel (the queue
  was deleted), channel close or connection close. The process owning the
  subject is monitored: when it exits, the consumer is cancelled on the
  broker (`basic.cancel` with nowait) and the deliveries it had not acked,
  including any still on their way, are rejected back to the queue. This is
  why each consumer tracks its unacked delivery tags. A named subject has
  no fixed owner and is not monitored. Everything the actor sends goes
  through `notify`, which drops a message for a name nobody holds right
  now; `process.send` would crash the connection instead.
- **`confirms`**: the next publish sequence number, the unconfirmed set,
  and the callers waiting in `confirm.wait`. `ack`/`nack` with `multiple`
  remove every number up to the tag. Waiters are answered when the set
  empties, with `Nacked` if any nack arrived since the previous answer.

Channel handles carry a `generation`. Ids are reused after a channel
closes, and the generation is how an old handle tells that its id now
belongs to a newer channel; the old handle gets `NotOpen`.

Closing a channel sets `closing`. Until `close-ok` arrives, replies to
methods sent before the close still go to their callers; deliveries,
returns, confirms and all content frames are discarded, as the spec
requires. When the broker
closes a channel itself, gamqp answers `close-ok` and fails every pending
caller with `ChannelClosed(code, text)`.

### Heartbeats

With a negotiated heartbeat of N seconds, the actor sends a heartbeat
frame every N/2 seconds. Any data from the broker counts as a sign of
life. After 2N seconds of silence the connection is dropped with
`ConnectionLost`.

### Protocol errors

A frame that cannot be decoded, or a method that makes no sense in the
current state (a body without a header, say), closes the connection with
reply code 501, 503 or 505 and fails everything with `ProtocolError`.
Frames for a channel id gamqp does not know are dropped: they can belong
to a channel that was just closed.

### Shutdown

Whatever ends the connection (`close`, a broker `connection.close`, the
socket going away, missed heartbeats, a protocol error), `shutdown` fails
every pending caller, notifies consumers, closes the socket and stops the
actor. `connection.close` waits for `close-ok` for at most
`call_timeout`; every concurrent caller is answered once the socket is
closed.
