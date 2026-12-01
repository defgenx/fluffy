//// AMQP 0-9-1 framing: method, content header, body and heartbeat frames.

import fluffy/amqp091/internal/codec
import fluffy/amqp091/internal/method.{type Method}
import fluffy/amqp091/message.{type Properties, Properties}
import gleam/bit_array
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result

pub const protocol_header = <<"AMQP":utf8, 0, 0, 9, 1>>

const frame_end = 0xCE

/// Type, channel and size fields plus the frame-end octet.
pub const overhead = 8

const basic_class_id = 60

pub type Frame {
  MethodFrame(channel: Int, method: Method)
  HeaderFrame(
    channel: Int,
    class_id: Int,
    body_size: Int,
    properties: Properties,
  )
  BodyFrame(channel: Int, payload: BitArray)
  Heartbeat
}

pub type DecodeError {
  /// The buffer holds less than one whole frame.
  Incomplete
  /// The broker sent its own protocol header: it does not speak 0-9-1.
  ProtocolHeader
  Malformed(String)
}

pub fn encode(frame: Frame) -> Result(BitArray, String) {
  case frame {
    MethodFrame(channel, m) -> {
      use payload <- result.map(method.encode(m))
      wrap(1, channel, payload)
    }
    HeaderFrame(channel, class_id, body_size, props) -> {
      use props <- result.map(encode_properties(props))
      wrap(2, channel, <<
        class_id:size(16),
        0:size(16),
        body_size:size(64),
        props:bits,
      >>)
    }
    BodyFrame(channel, payload) -> Ok(wrap(3, channel, payload))
    Heartbeat -> Ok(wrap(8, 0, <<>>))
  }
}

fn wrap(kind: Int, channel: Int, payload: BitArray) -> BitArray {
  <<
    kind:size(8),
    channel:size(16),
    bit_array.byte_size(payload):size(32),
    payload:bits,
    frame_end:size(8),
  >>
}

/// The frames carrying one content-bearing method, with the body split so
/// that no frame exceeds `frame_max` bytes (0 means unlimited).
pub fn content(
  channel: Int,
  m: Method,
  props: Properties,
  body: BitArray,
  frame_max: Int,
) -> List(Frame) {
  let size = bit_array.byte_size(body)
  let chunk = case frame_max {
    0 -> size
    _ -> frame_max - overhead
  }
  [
    MethodFrame(channel, m),
    HeaderFrame(channel, basic_class_id, size, props),
    ..list.map(split(body, chunk, []), BodyFrame(channel, _))
  ]
}

fn split(body: BitArray, chunk: Int, acc: List(BitArray)) -> List(BitArray) {
  let size = bit_array.byte_size(body)
  case size <= chunk {
    True if size == 0 -> list.reverse(acc)
    True -> list.reverse([body, ..acc])
    False -> {
      let assert Ok(head) = bit_array.slice(body, 0, chunk)
      let assert Ok(tail) = bit_array.slice(body, chunk, size - chunk)
      split(tail, chunk, [head, ..acc])
    }
  }
}

/// Decodes the first frame in `buffer` and returns it with the unread rest.
pub fn decode(buffer: BitArray) -> Result(#(Frame, BitArray), DecodeError) {
  case buffer {
    <<"AMQP":utf8, _:bytes>> -> Error(ProtocolHeader)
    <<kind:size(8), channel:size(16), size:size(32), rest:bytes>> ->
      case bit_array.byte_size(rest) > size {
        False -> Error(Incomplete)
        True ->
          case rest {
            <<payload:bytes-size(size), end:size(8), rest:bytes>>
              if end == frame_end
            -> {
              use frame <- result.map(decode_payload(kind, channel, payload))
              #(frame, rest)
            }
            _ -> Error(Malformed("missing frame-end octet"))
          }
      }
    _ -> Error(Incomplete)
  }
}

fn decode_payload(
  kind: Int,
  channel: Int,
  payload: BitArray,
) -> Result(Frame, DecodeError) {
  case kind {
    1 ->
      method.decode(payload)
      |> result.map(MethodFrame(channel, _))
      |> result.replace_error(Malformed("undecodable method frame"))
    2 ->
      case payload {
        <<class_id:size(16), _weight:size(16), body_size:size(64), rest:bytes>> ->
          decode_properties(rest)
          |> result.map(HeaderFrame(channel, class_id, body_size, _))
          |> result.replace_error(Malformed("undecodable content header"))
        _ -> Error(Malformed("short content header"))
      }
    3 -> Ok(BodyFrame(channel, payload))
    8 -> Ok(Heartbeat)
    _ -> Error(Malformed("unknown frame type " <> int.to_string(kind)))
  }
}

// Content properties ------------------------------------------------------------
// Flag bits run from bit 15 (content-type) down to bit 2 (cluster-id), in the
// same order as the property list that follows them.

fn encode_properties(p: Properties) -> Result(BitArray, String) {
  let fields = [
    option.map(p.content_type, codec.ShortStr),
    option.map(p.content_encoding, codec.ShortStr),
    option.map(p.headers, codec.FieldTable),
    option.map(p.delivery_mode, codec.Octet),
    option.map(p.priority, codec.Octet),
    option.map(p.correlation_id, codec.ShortStr),
    option.map(p.reply_to, codec.ShortStr),
    option.map(p.expiration, codec.ShortStr),
    option.map(p.message_id, codec.ShortStr),
    option.map(p.timestamp, codec.LongLong),
    option.map(p.kind, codec.ShortStr),
    option.map(p.user_id, codec.ShortStr),
    option.map(p.app_id, codec.ShortStr),
    option.map(p.cluster_id, codec.ShortStr),
  ]
  let flags =
    list.index_fold(fields, 0, fn(acc, field, i) {
      case field {
        Some(_) -> acc + int.bitwise_shift_left(1, 15 - i)
        None -> acc
      }
    })
  use body <- result.map(codec.encode(option.values(fields)))
  <<flags:size(16), body:bits>>
}

fn decode_properties(bits: BitArray) -> Result(Properties, Nil) {
  use #(flags, b) <- result.try(codec.short(bits))
  let has = fn(i) {
    int.bitwise_and(flags, int.bitwise_shift_left(1, 15 - i)) != 0
  }
  use #(content_type, b) <- result.try(optional(has(0), b, codec.shortstr))
  use #(content_encoding, b) <- result.try(optional(has(1), b, codec.shortstr))
  use #(headers, b) <- result.try(optional(has(2), b, codec.field_table))
  use #(delivery_mode, b) <- result.try(optional(has(3), b, codec.octet))
  use #(priority, b) <- result.try(optional(has(4), b, codec.octet))
  use #(correlation_id, b) <- result.try(optional(has(5), b, codec.shortstr))
  use #(reply_to, b) <- result.try(optional(has(6), b, codec.shortstr))
  use #(expiration, b) <- result.try(optional(has(7), b, codec.shortstr))
  use #(message_id, b) <- result.try(optional(has(8), b, codec.shortstr))
  use #(timestamp, b) <- result.try(optional(has(9), b, codec.longlong))
  use #(kind, b) <- result.try(optional(has(10), b, codec.shortstr))
  use #(user_id, b) <- result.try(optional(has(11), b, codec.shortstr))
  use #(app_id, b) <- result.try(optional(has(12), b, codec.shortstr))
  use #(cluster_id, _) <- result.try(optional(has(13), b, codec.shortstr))
  Ok(Properties(
    content_type:,
    content_encoding:,
    headers:,
    delivery_mode:,
    priority:,
    correlation_id:,
    reply_to:,
    expiration:,
    message_id:,
    timestamp:,
    kind:,
    user_id:,
    app_id:,
    cluster_id:,
  ))
}

fn optional(
  present: Bool,
  bits: BitArray,
  decoder: fn(BitArray) -> codec.Decoded(a),
) -> codec.Decoded(Option(a)) {
  case present {
    False -> Ok(#(None, bits))
    True -> {
      use #(v, rest) <- result.map(decoder(bits))
      #(Some(v), rest)
    }
  }
}
