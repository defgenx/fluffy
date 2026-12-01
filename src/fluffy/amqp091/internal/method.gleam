//// Every AMQP 0-9-1 method, in both directions, with its wire encoding.
////
//// Deprecated `reserved` arguments (tickets, `insist`, `known-hosts`...) are
//// written as zero values and dropped when decoding.

import fluffy/amqp091/internal/codec.{
  Bits, FieldTable, Long, LongLong, LongStr, Octet, Short, ShortStr,
}
import fluffy/amqp091/table.{type Table}
import gleam/result

pub type Method {
  ConnectionStart(
    version_major: Int,
    version_minor: Int,
    server_properties: Table,
    mechanisms: BitArray,
    locales: BitArray,
  )
  ConnectionStartOk(
    client_properties: Table,
    mechanism: String,
    response: BitArray,
    locale: String,
  )
  ConnectionSecure(challenge: BitArray)
  ConnectionSecureOk(response: BitArray)
  ConnectionTune(channel_max: Int, frame_max: Int, heartbeat: Int)
  ConnectionTuneOk(channel_max: Int, frame_max: Int, heartbeat: Int)
  ConnectionOpen(virtual_host: String)
  ConnectionOpenOk
  ConnectionClose(
    reply_code: Int,
    reply_text: String,
    class_id: Int,
    method_id: Int,
  )
  ConnectionCloseOk
  ConnectionBlocked(reason: String)
  ConnectionUnblocked
  ConnectionUpdateSecret(new_secret: BitArray, reason: String)
  ConnectionUpdateSecretOk

  ChannelOpen
  ChannelOpenOk
  ChannelFlow(active: Bool)
  ChannelFlowOk(active: Bool)
  ChannelClose(
    reply_code: Int,
    reply_text: String,
    class_id: Int,
    method_id: Int,
  )
  ChannelCloseOk

  ExchangeDeclare(
    exchange: String,
    kind: String,
    passive: Bool,
    durable: Bool,
    auto_delete: Bool,
    internal: Bool,
    nowait: Bool,
    arguments: Table,
  )
  ExchangeDeclareOk
  ExchangeDelete(exchange: String, if_unused: Bool, nowait: Bool)
  ExchangeDeleteOk
  ExchangeBind(
    destination: String,
    source: String,
    routing_key: String,
    nowait: Bool,
    arguments: Table,
  )
  ExchangeBindOk
  ExchangeUnbind(
    destination: String,
    source: String,
    routing_key: String,
    nowait: Bool,
    arguments: Table,
  )
  ExchangeUnbindOk

  QueueDeclare(
    queue: String,
    passive: Bool,
    durable: Bool,
    exclusive: Bool,
    auto_delete: Bool,
    nowait: Bool,
    arguments: Table,
  )
  QueueDeclareOk(queue: String, message_count: Int, consumer_count: Int)
  QueueBind(
    queue: String,
    exchange: String,
    routing_key: String,
    nowait: Bool,
    arguments: Table,
  )
  QueueBindOk
  QueuePurge(queue: String, nowait: Bool)
  QueuePurgeOk(message_count: Int)
  QueueDelete(queue: String, if_unused: Bool, if_empty: Bool, nowait: Bool)
  QueueDeleteOk(message_count: Int)
  QueueUnbind(
    queue: String,
    exchange: String,
    routing_key: String,
    arguments: Table,
  )
  QueueUnbindOk

  BasicQos(prefetch_size: Int, prefetch_count: Int, global: Bool)
  BasicQosOk
  BasicConsume(
    queue: String,
    consumer_tag: String,
    no_local: Bool,
    no_ack: Bool,
    exclusive: Bool,
    nowait: Bool,
    arguments: Table,
  )
  BasicConsumeOk(consumer_tag: String)
  BasicCancel(consumer_tag: String, nowait: Bool)
  BasicCancelOk(consumer_tag: String)
  BasicPublish(
    exchange: String,
    routing_key: String,
    mandatory: Bool,
    immediate: Bool,
  )
  BasicReturn(
    reply_code: Int,
    reply_text: String,
    exchange: String,
    routing_key: String,
  )
  BasicDeliver(
    consumer_tag: String,
    delivery_tag: Int,
    redelivered: Bool,
    exchange: String,
    routing_key: String,
  )
  BasicGet(queue: String, no_ack: Bool)
  BasicGetOk(
    delivery_tag: Int,
    redelivered: Bool,
    exchange: String,
    routing_key: String,
    message_count: Int,
  )
  BasicGetEmpty
  BasicAck(delivery_tag: Int, multiple: Bool)
  BasicReject(delivery_tag: Int, requeue: Bool)
  BasicRecoverAsync(requeue: Bool)
  BasicRecover(requeue: Bool)
  BasicRecoverOk
  BasicNack(delivery_tag: Int, multiple: Bool, requeue: Bool)

  ConfirmSelect(nowait: Bool)
  ConfirmSelectOk

  TxSelect
  TxSelectOk
  TxCommit
  TxCommitOk
  TxRollback
  TxRollbackOk
}

/// The `#(class_id, method_id)` pair identifying a method on the wire.
pub fn id(method: Method) -> #(Int, Int) {
  case method {
    ConnectionStart(..) -> #(10, 10)
    ConnectionStartOk(..) -> #(10, 11)
    ConnectionSecure(..) -> #(10, 20)
    ConnectionSecureOk(..) -> #(10, 21)
    ConnectionTune(..) -> #(10, 30)
    ConnectionTuneOk(..) -> #(10, 31)
    ConnectionOpen(..) -> #(10, 40)
    ConnectionOpenOk -> #(10, 41)
    ConnectionClose(..) -> #(10, 50)
    ConnectionCloseOk -> #(10, 51)
    ConnectionBlocked(..) -> #(10, 60)
    ConnectionUnblocked -> #(10, 61)
    ConnectionUpdateSecret(..) -> #(10, 70)
    ConnectionUpdateSecretOk -> #(10, 71)
    ChannelOpen -> #(20, 10)
    ChannelOpenOk -> #(20, 11)
    ChannelFlow(..) -> #(20, 20)
    ChannelFlowOk(..) -> #(20, 21)
    ChannelClose(..) -> #(20, 40)
    ChannelCloseOk -> #(20, 41)
    ExchangeDeclare(..) -> #(40, 10)
    ExchangeDeclareOk -> #(40, 11)
    ExchangeDelete(..) -> #(40, 20)
    ExchangeDeleteOk -> #(40, 21)
    ExchangeBind(..) -> #(40, 30)
    ExchangeBindOk -> #(40, 31)
    ExchangeUnbind(..) -> #(40, 40)
    ExchangeUnbindOk -> #(40, 51)
    QueueDeclare(..) -> #(50, 10)
    QueueDeclareOk(..) -> #(50, 11)
    QueueBind(..) -> #(50, 20)
    QueueBindOk -> #(50, 21)
    QueuePurge(..) -> #(50, 30)
    QueuePurgeOk(..) -> #(50, 31)
    QueueDelete(..) -> #(50, 40)
    QueueDeleteOk(..) -> #(50, 41)
    QueueUnbind(..) -> #(50, 50)
    QueueUnbindOk -> #(50, 51)
    BasicQos(..) -> #(60, 10)
    BasicQosOk -> #(60, 11)
    BasicConsume(..) -> #(60, 20)
    BasicConsumeOk(..) -> #(60, 21)
    BasicCancel(..) -> #(60, 30)
    BasicCancelOk(..) -> #(60, 31)
    BasicPublish(..) -> #(60, 40)
    BasicReturn(..) -> #(60, 50)
    BasicDeliver(..) -> #(60, 60)
    BasicGet(..) -> #(60, 70)
    BasicGetOk(..) -> #(60, 71)
    BasicGetEmpty -> #(60, 72)
    BasicAck(..) -> #(60, 80)
    BasicReject(..) -> #(60, 90)
    BasicRecoverAsync(..) -> #(60, 100)
    BasicRecover(..) -> #(60, 110)
    BasicRecoverOk -> #(60, 111)
    BasicNack(..) -> #(60, 120)
    ConfirmSelect(..) -> #(85, 10)
    ConfirmSelectOk -> #(85, 11)
    TxSelect -> #(90, 10)
    TxSelectOk -> #(90, 11)
    TxCommit -> #(90, 20)
    TxCommitOk -> #(90, 21)
    TxRollback -> #(90, 30)
    TxRollbackOk -> #(90, 31)
  }
}

/// Whether the method is followed by a content header and body frames.
pub fn has_content(method: Method) -> Bool {
  case method {
    BasicPublish(..) | BasicReturn(..) | BasicDeliver(..) | BasicGetOk(..) ->
      True
    _ -> False
  }
}

/// Encodes the method frame payload: class id, method id and arguments.
pub fn encode(method: Method) -> Result(BitArray, String) {
  let #(class_id, method_id) = id(method)
  use args <- result.map(codec.encode(arguments(method)))
  <<class_id:size(16), method_id:size(16), args:bits>>
}

fn arguments(method: Method) -> List(codec.Field) {
  case method {
    ConnectionStart(major, minor, props, mechanisms, locales) -> [
      Octet(major),
      Octet(minor),
      FieldTable(props),
      LongStr(mechanisms),
      LongStr(locales),
    ]
    ConnectionStartOk(props, mechanism, response, locale) -> [
      FieldTable(props),
      ShortStr(mechanism),
      LongStr(response),
      ShortStr(locale),
    ]
    ConnectionSecure(challenge) -> [LongStr(challenge)]
    ConnectionSecureOk(response) -> [LongStr(response)]
    ConnectionTune(c, f, h) | ConnectionTuneOk(c, f, h) -> [
      Short(c),
      Long(f),
      Short(h),
    ]
    ConnectionOpen(vhost) -> [ShortStr(vhost), ShortStr(""), Bits([False])]
    ConnectionOpenOk -> [ShortStr("")]
    ConnectionClose(code, text, class_id, method_id)
    | ChannelClose(code, text, class_id, method_id) -> [
      Short(code),
      ShortStr(text),
      Short(class_id),
      Short(method_id),
    ]
    ConnectionBlocked(reason) -> [ShortStr(reason)]
    ConnectionUpdateSecret(secret, reason) -> [
      LongStr(secret),
      ShortStr(reason),
    ]
    ChannelOpen -> [ShortStr("")]
    ChannelOpenOk -> [LongStr(<<>>)]
    ChannelFlow(active) | ChannelFlowOk(active) -> [Bits([active])]
    ExchangeDeclare(
      name,
      kind,
      passive,
      durable,
      auto_delete,
      internal,
      nowait,
      args,
    ) -> [
      Short(0),
      ShortStr(name),
      ShortStr(kind),
      Bits([passive, durable, auto_delete, internal, nowait]),
      FieldTable(args),
    ]
    ExchangeDelete(name, if_unused, nowait) -> [
      Short(0),
      ShortStr(name),
      Bits([if_unused, nowait]),
    ]
    ExchangeBind(destination, source, key, nowait, args)
    | ExchangeUnbind(destination, source, key, nowait, args) -> [
      Short(0),
      ShortStr(destination),
      ShortStr(source),
      ShortStr(key),
      Bits([nowait]),
      FieldTable(args),
    ]
    QueueDeclare(name, passive, durable, exclusive, auto_delete, nowait, args) -> [
      Short(0),
      ShortStr(name),
      Bits([passive, durable, exclusive, auto_delete, nowait]),
      FieldTable(args),
    ]
    QueueDeclareOk(name, messages, consumers) -> [
      ShortStr(name),
      Long(messages),
      Long(consumers),
    ]
    QueueBind(name, exchange, key, nowait, args) -> [
      Short(0),
      ShortStr(name),
      ShortStr(exchange),
      ShortStr(key),
      Bits([nowait]),
      FieldTable(args),
    ]
    QueuePurge(name, nowait) -> [Short(0), ShortStr(name), Bits([nowait])]
    QueuePurgeOk(count) | QueueDeleteOk(count) -> [Long(count)]
    QueueDelete(name, if_unused, if_empty, nowait) -> [
      Short(0),
      ShortStr(name),
      Bits([if_unused, if_empty, nowait]),
    ]
    QueueUnbind(name, exchange, key, args) -> [
      Short(0),
      ShortStr(name),
      ShortStr(exchange),
      ShortStr(key),
      FieldTable(args),
    ]
    BasicQos(size, count, global) -> [Long(size), Short(count), Bits([global])]
    BasicConsume(queue, tag, no_local, no_ack, exclusive, nowait, args) -> [
      Short(0),
      ShortStr(queue),
      ShortStr(tag),
      Bits([no_local, no_ack, exclusive, nowait]),
      FieldTable(args),
    ]
    BasicConsumeOk(tag) | BasicCancelOk(tag) -> [ShortStr(tag)]
    BasicCancel(tag, nowait) -> [ShortStr(tag), Bits([nowait])]
    BasicPublish(exchange, key, mandatory, immediate) -> [
      Short(0),
      ShortStr(exchange),
      ShortStr(key),
      Bits([mandatory, immediate]),
    ]
    BasicReturn(code, text, exchange, key) -> [
      Short(code),
      ShortStr(text),
      ShortStr(exchange),
      ShortStr(key),
    ]
    BasicDeliver(tag, delivery_tag, redelivered, exchange, key) -> [
      ShortStr(tag),
      LongLong(delivery_tag),
      Bits([redelivered]),
      ShortStr(exchange),
      ShortStr(key),
    ]
    BasicGet(queue, no_ack) -> [Short(0), ShortStr(queue), Bits([no_ack])]
    BasicGetOk(delivery_tag, redelivered, exchange, key, count) -> [
      LongLong(delivery_tag),
      Bits([redelivered]),
      ShortStr(exchange),
      ShortStr(key),
      Long(count),
    ]
    BasicGetEmpty -> [ShortStr("")]
    BasicAck(tag, multiple) -> [LongLong(tag), Bits([multiple])]
    BasicReject(tag, requeue) -> [LongLong(tag), Bits([requeue])]
    BasicRecoverAsync(requeue) | BasicRecover(requeue) -> [Bits([requeue])]
    BasicNack(tag, multiple, requeue) -> [
      LongLong(tag),
      Bits([multiple, requeue]),
    ]
    ConfirmSelect(nowait) -> [Bits([nowait])]
    ConnectionCloseOk
    | ConnectionUnblocked
    | ConnectionUpdateSecretOk
    | ChannelCloseOk
    | ExchangeDeclareOk
    | ExchangeDeleteOk
    | ExchangeBindOk
    | ExchangeUnbindOk
    | QueueBindOk
    | QueueUnbindOk
    | BasicQosOk
    | BasicRecoverOk
    | ConfirmSelectOk
    | TxSelect
    | TxSelectOk
    | TxCommit
    | TxCommitOk
    | TxRollback
    | TxRollbackOk -> []
  }
}

/// Decodes a method frame payload. Trailing bytes are rejected.
pub fn decode(payload: BitArray) -> Result(Method, Nil) {
  use #(class_id, rest) <- result.try(codec.short(payload))
  use #(method_id, rest) <- result.try(codec.short(rest))
  use #(method, rest) <- result.try(decode_arguments(class_id, method_id, rest))
  case rest {
    <<>> -> Ok(method)
    _ -> Error(Nil)
  }
}

fn done(method: Method, rest: BitArray) -> codec.Decoded(Method) {
  Ok(#(method, rest))
}

fn decode_arguments(
  class_id: Int,
  method_id: Int,
  b: BitArray,
) -> codec.Decoded(Method) {
  case class_id, method_id {
    10, 10 -> {
      use #(major, b) <- result.try(codec.octet(b))
      use #(minor, b) <- result.try(codec.octet(b))
      use #(props, b) <- result.try(codec.field_table(b))
      use #(mechanisms, b) <- result.try(codec.longstr(b))
      use #(locales, b) <- result.try(codec.longstr(b))
      done(ConnectionStart(major, minor, props, mechanisms, locales), b)
    }
    10, 11 -> {
      use #(props, b) <- result.try(codec.field_table(b))
      use #(mechanism, b) <- result.try(codec.shortstr(b))
      use #(response, b) <- result.try(codec.longstr(b))
      use #(locale, b) <- result.try(codec.shortstr(b))
      done(ConnectionStartOk(props, mechanism, response, locale), b)
    }
    10, 20 -> {
      use #(challenge, b) <- result.try(codec.longstr(b))
      done(ConnectionSecure(challenge), b)
    }
    10, 21 -> {
      use #(response, b) <- result.try(codec.longstr(b))
      done(ConnectionSecureOk(response), b)
    }
    10, 30 | 10, 31 -> {
      use #(channel_max, b) <- result.try(codec.short(b))
      use #(frame_max, b) <- result.try(codec.long(b))
      use #(heartbeat, b) <- result.try(codec.short(b))
      case method_id {
        30 -> done(ConnectionTune(channel_max, frame_max, heartbeat), b)
        _ -> done(ConnectionTuneOk(channel_max, frame_max, heartbeat), b)
      }
    }
    10, 40 -> {
      use #(vhost, b) <- result.try(codec.shortstr(b))
      use #(_, b) <- result.try(codec.shortstr(b))
      use #(_, b) <- result.try(codec.bit(b))
      done(ConnectionOpen(vhost), b)
    }
    10, 41 -> {
      use #(_, b) <- result.try(codec.shortstr(b))
      done(ConnectionOpenOk, b)
    }
    10, 50 | 20, 40 -> {
      use #(code, b) <- result.try(codec.short(b))
      use #(text, b) <- result.try(codec.shortstr(b))
      use #(cid, b) <- result.try(codec.short(b))
      use #(mid, b) <- result.try(codec.short(b))
      case class_id {
        10 -> done(ConnectionClose(code, text, cid, mid), b)
        _ -> done(ChannelClose(code, text, cid, mid), b)
      }
    }
    10, 51 -> done(ConnectionCloseOk, b)
    10, 60 -> {
      use #(reason, b) <- result.try(codec.shortstr(b))
      done(ConnectionBlocked(reason), b)
    }
    10, 61 -> done(ConnectionUnblocked, b)
    10, 70 -> {
      use #(secret, b) <- result.try(codec.longstr(b))
      use #(reason, b) <- result.try(codec.shortstr(b))
      done(ConnectionUpdateSecret(secret, reason), b)
    }
    10, 71 -> done(ConnectionUpdateSecretOk, b)

    20, 10 -> {
      use #(_, b) <- result.try(codec.shortstr(b))
      done(ChannelOpen, b)
    }
    20, 11 -> {
      use #(_, b) <- result.try(codec.longstr(b))
      done(ChannelOpenOk, b)
    }
    20, 20 -> {
      use #(active, b) <- result.try(codec.bit(b))
      done(ChannelFlow(active), b)
    }
    20, 21 -> {
      use #(active, b) <- result.try(codec.bit(b))
      done(ChannelFlowOk(active), b)
    }
    20, 41 -> done(ChannelCloseOk, b)

    40, 10 -> {
      use #(_, b) <- result.try(codec.short(b))
      use #(name, b) <- result.try(codec.shortstr(b))
      use #(kind, b) <- result.try(codec.shortstr(b))
      use #(flags, b) <- result.try(codec.bits(b, 5))
      use #(args, b) <- result.try(codec.field_table(b))
      case flags {
        [passive, durable, auto_delete, internal, nowait] ->
          done(
            ExchangeDeclare(
              name,
              kind,
              passive,
              durable,
              auto_delete,
              internal,
              nowait,
              args,
            ),
            b,
          )
        _ -> Error(Nil)
      }
    }
    40, 11 -> done(ExchangeDeclareOk, b)
    40, 20 -> {
      use #(_, b) <- result.try(codec.short(b))
      use #(name, b) <- result.try(codec.shortstr(b))
      use #(flags, b) <- result.try(codec.bits(b, 2))
      case flags {
        [if_unused, nowait] -> done(ExchangeDelete(name, if_unused, nowait), b)
        _ -> Error(Nil)
      }
    }
    40, 21 -> done(ExchangeDeleteOk, b)
    40, 30 | 40, 40 -> {
      use #(_, b) <- result.try(codec.short(b))
      use #(destination, b) <- result.try(codec.shortstr(b))
      use #(source, b) <- result.try(codec.shortstr(b))
      use #(key, b) <- result.try(codec.shortstr(b))
      use #(nowait, b) <- result.try(codec.bit(b))
      use #(args, b) <- result.try(codec.field_table(b))
      case method_id {
        30 -> done(ExchangeBind(destination, source, key, nowait, args), b)
        _ -> done(ExchangeUnbind(destination, source, key, nowait, args), b)
      }
    }
    40, 31 -> done(ExchangeBindOk, b)
    40, 51 -> done(ExchangeUnbindOk, b)

    50, 10 -> {
      use #(_, b) <- result.try(codec.short(b))
      use #(name, b) <- result.try(codec.shortstr(b))
      use #(flags, b) <- result.try(codec.bits(b, 5))
      use #(args, b) <- result.try(codec.field_table(b))
      case flags {
        [passive, durable, exclusive, auto_delete, nowait] ->
          done(
            QueueDeclare(
              name,
              passive,
              durable,
              exclusive,
              auto_delete,
              nowait,
              args,
            ),
            b,
          )
        _ -> Error(Nil)
      }
    }
    50, 11 -> {
      use #(name, b) <- result.try(codec.shortstr(b))
      use #(messages, b) <- result.try(codec.long(b))
      use #(consumers, b) <- result.try(codec.long(b))
      done(QueueDeclareOk(name, messages, consumers), b)
    }
    50, 20 -> {
      use #(_, b) <- result.try(codec.short(b))
      use #(name, b) <- result.try(codec.shortstr(b))
      use #(exchange, b) <- result.try(codec.shortstr(b))
      use #(key, b) <- result.try(codec.shortstr(b))
      use #(nowait, b) <- result.try(codec.bit(b))
      use #(args, b) <- result.try(codec.field_table(b))
      done(QueueBind(name, exchange, key, nowait, args), b)
    }
    50, 21 -> done(QueueBindOk, b)
    50, 30 -> {
      use #(_, b) <- result.try(codec.short(b))
      use #(name, b) <- result.try(codec.shortstr(b))
      use #(nowait, b) <- result.try(codec.bit(b))
      done(QueuePurge(name, nowait), b)
    }
    50, 31 -> {
      use #(count, b) <- result.try(codec.long(b))
      done(QueuePurgeOk(count), b)
    }
    50, 40 -> {
      use #(_, b) <- result.try(codec.short(b))
      use #(name, b) <- result.try(codec.shortstr(b))
      use #(flags, b) <- result.try(codec.bits(b, 3))
      case flags {
        [if_unused, if_empty, nowait] ->
          done(QueueDelete(name, if_unused, if_empty, nowait), b)
        _ -> Error(Nil)
      }
    }
    50, 41 -> {
      use #(count, b) <- result.try(codec.long(b))
      done(QueueDeleteOk(count), b)
    }
    50, 50 -> {
      use #(_, b) <- result.try(codec.short(b))
      use #(name, b) <- result.try(codec.shortstr(b))
      use #(exchange, b) <- result.try(codec.shortstr(b))
      use #(key, b) <- result.try(codec.shortstr(b))
      use #(args, b) <- result.try(codec.field_table(b))
      done(QueueUnbind(name, exchange, key, args), b)
    }
    50, 51 -> done(QueueUnbindOk, b)

    60, 10 -> {
      use #(size, b) <- result.try(codec.long(b))
      use #(count, b) <- result.try(codec.short(b))
      use #(global, b) <- result.try(codec.bit(b))
      done(BasicQos(size, count, global), b)
    }
    60, 11 -> done(BasicQosOk, b)
    60, 20 -> {
      use #(_, b) <- result.try(codec.short(b))
      use #(queue, b) <- result.try(codec.shortstr(b))
      use #(tag, b) <- result.try(codec.shortstr(b))
      use #(flags, b) <- result.try(codec.bits(b, 4))
      use #(args, b) <- result.try(codec.field_table(b))
      case flags {
        [no_local, no_ack, exclusive, nowait] ->
          done(
            BasicConsume(queue, tag, no_local, no_ack, exclusive, nowait, args),
            b,
          )
        _ -> Error(Nil)
      }
    }
    60, 21 -> {
      use #(tag, b) <- result.try(codec.shortstr(b))
      done(BasicConsumeOk(tag), b)
    }
    60, 30 -> {
      use #(tag, b) <- result.try(codec.shortstr(b))
      use #(nowait, b) <- result.try(codec.bit(b))
      done(BasicCancel(tag, nowait), b)
    }
    60, 31 -> {
      use #(tag, b) <- result.try(codec.shortstr(b))
      done(BasicCancelOk(tag), b)
    }
    60, 40 -> {
      use #(_, b) <- result.try(codec.short(b))
      use #(exchange, b) <- result.try(codec.shortstr(b))
      use #(key, b) <- result.try(codec.shortstr(b))
      use #(flags, b) <- result.try(codec.bits(b, 2))
      case flags {
        [mandatory, immediate] ->
          done(BasicPublish(exchange, key, mandatory, immediate), b)
        _ -> Error(Nil)
      }
    }
    60, 50 -> {
      use #(code, b) <- result.try(codec.short(b))
      use #(text, b) <- result.try(codec.shortstr(b))
      use #(exchange, b) <- result.try(codec.shortstr(b))
      use #(key, b) <- result.try(codec.shortstr(b))
      done(BasicReturn(code, text, exchange, key), b)
    }
    60, 60 -> {
      use #(tag, b) <- result.try(codec.shortstr(b))
      use #(delivery_tag, b) <- result.try(codec.longlong(b))
      use #(redelivered, b) <- result.try(codec.bit(b))
      use #(exchange, b) <- result.try(codec.shortstr(b))
      use #(key, b) <- result.try(codec.shortstr(b))
      done(BasicDeliver(tag, delivery_tag, redelivered, exchange, key), b)
    }
    60, 70 -> {
      use #(_, b) <- result.try(codec.short(b))
      use #(queue, b) <- result.try(codec.shortstr(b))
      use #(no_ack, b) <- result.try(codec.bit(b))
      done(BasicGet(queue, no_ack), b)
    }
    60, 71 -> {
      use #(delivery_tag, b) <- result.try(codec.longlong(b))
      use #(redelivered, b) <- result.try(codec.bit(b))
      use #(exchange, b) <- result.try(codec.shortstr(b))
      use #(key, b) <- result.try(codec.shortstr(b))
      use #(count, b) <- result.try(codec.long(b))
      done(BasicGetOk(delivery_tag, redelivered, exchange, key, count), b)
    }
    60, 72 -> {
      use #(_, b) <- result.try(codec.shortstr(b))
      done(BasicGetEmpty, b)
    }
    60, 80 -> {
      use #(tag, b) <- result.try(codec.longlong(b))
      use #(multiple, b) <- result.try(codec.bit(b))
      done(BasicAck(tag, multiple), b)
    }
    60, 90 -> {
      use #(tag, b) <- result.try(codec.longlong(b))
      use #(requeue, b) <- result.try(codec.bit(b))
      done(BasicReject(tag, requeue), b)
    }
    60, 100 -> {
      use #(requeue, b) <- result.try(codec.bit(b))
      done(BasicRecoverAsync(requeue), b)
    }
    60, 110 -> {
      use #(requeue, b) <- result.try(codec.bit(b))
      done(BasicRecover(requeue), b)
    }
    60, 111 -> done(BasicRecoverOk, b)
    60, 120 -> {
      use #(tag, b) <- result.try(codec.longlong(b))
      use #(flags, b) <- result.try(codec.bits(b, 2))
      case flags {
        [multiple, requeue] -> done(BasicNack(tag, multiple, requeue), b)
        _ -> Error(Nil)
      }
    }

    85, 10 -> {
      use #(nowait, b) <- result.try(codec.bit(b))
      done(ConfirmSelect(nowait), b)
    }
    85, 11 -> done(ConfirmSelectOk, b)

    90, 10 -> done(TxSelect, b)
    90, 11 -> done(TxSelectOk, b)
    90, 20 -> done(TxCommit, b)
    90, 21 -> done(TxCommitOk, b)
    90, 30 -> done(TxRollback, b)
    90, 31 -> done(TxRollbackOk, b)

    _, _ -> Error(Nil)
  }
}
