import gamqp/amqp091/internal/codec
import gamqp/amqp091/internal/frame
import gamqp/amqp091/internal/method
import gamqp/amqp091/message
import gamqp/amqp091/table
import gleam/bit_array
import gleam/list
import gleam/option.{None, Some}

pub fn table_round_trip_test() {
  let t = [
    #("bool", table.Bool(True)),
    #("int8", table.Int8(-5)),
    #("uint8", table.UInt8(250)),
    #("int16", table.Int16(-30_000)),
    #("uint16", table.UInt16(60_000)),
    #("int32", table.Int32(-2_000_000_000)),
    #("uint32", table.UInt32(4_000_000_000)),
    #("int64", table.Int64(-9_000_000_000_000)),
    #("float", table.Float64(3.5)),
    #("float32", table.Float32(0.25)),
    #("decimal", table.Decimal(2, 12_345)),
    #("text", table.LongString("héllo")),
    #("bytes", table.Bytes(<<0, 255, 1>>)),
    #("array", table.Array([table.Int32(1), table.LongString("two")])),
    #("time", table.Timestamp(1_700_000_000)),
    #("nested", table.Table([#("deep", table.Void)])),
  ]
  let assert Ok(encoded) = codec.encode_table(t)
  let assert Ok(#(decoded, <<>>)) = codec.field_table(encoded)
  assert decoded == t
}

pub fn invalid_utf8_long_string_decodes_as_bytes_test() {
  let entry = <<1, "k":utf8, "S":utf8, 2:size(32), 0xFF, 0xFE>>
  let assert Ok(#(decoded, <<>>)) =
    codec.field_table(<<{ bit_array.byte_size(entry) }:size(32), entry:bits>>)
  assert decoded == [#("k", table.Bytes(<<0xFF, 0xFE>>))]
}

pub fn short_string_limit_test() {
  let assert Ok(_) = codec.short_string(string_of(255))
  let assert Error(_) = codec.short_string(string_of(256))
}

pub fn bits_are_packed_lsb_first_test() {
  let assert Ok(<<0b00010010>>) =
    codec.encode([codec.Bits([False, True, False, False, True])])
}

pub fn methods_round_trip_test() {
  let methods = [
    method.ConnectionStartOk(
      [#("product", table.LongString("gamqp"))],
      "PLAIN",
      <<0, "u":utf8, 0, "p":utf8>>,
      "en_US",
    ),
    method.ConnectionTune(2047, 131_072, 60),
    method.ConnectionOpen("/"),
    method.ConnectionClose(320, "CONNECTION_FORCED", 0, 0),
    method.ChannelFlow(True),
    method.ExchangeDeclare("logs", "topic", False, True, False, True, False, [
      #("alternate-exchange", table.LongString("ae")),
    ]),
    method.ExchangeUnbindOk,
    method.QueueDeclare("jobs", False, True, False, True, False, []),
    method.QueueDeclareOk("amq.gen-1", 3, 1),
    method.QueueDelete("jobs", True, False, True),
    method.BasicConsume("jobs", "ctag", False, True, True, False, []),
    method.BasicDeliver("ctag", 18_446_744_073_709_551_615, True, "logs", "a.b"),
    method.BasicGetOk(7, False, "", "jobs", 12),
    method.BasicGetEmpty,
    method.BasicNack(42, True, False),
    method.ConfirmSelect(False),
    method.TxCommitOk,
  ]
  list.each(methods, fn(m) {
    let assert Ok(encoded) = method.encode(m)
    let assert Ok(decoded) = method.decode(encoded)
    assert decoded == m
  })
}

pub fn trailing_bytes_are_rejected_test() {
  let assert Ok(encoded) = method.encode(method.BasicAck(1, False))
  let assert Error(Nil) = method.decode(<<encoded:bits, 0>>)
}

pub fn frame_round_trip_test() {
  let props =
    message.text("hi")
    |> message.persistent
    |> message.headers([#("x-retry", table.Int32(2))])
    |> message.timestamp(1_700_000_000)
  let frames =
    frame.content(
      3,
      method.BasicPublish("", "jobs", True, False),
      props.properties,
      props.payload,
      4096,
    )
  let assert Ok(encoded) = list.try_map(frames, frame.encode)
  let decoded = decode_all(bit_array.concat(encoded), [])
  assert decoded == frames
}

pub fn incomplete_frames_wait_for_more_data_test() {
  let assert Ok(bytes) = frame.encode(frame.MethodFrame(1, method.ChannelOpen))
  let size = bit_array.byte_size(bytes)
  let assert Ok(partial) = bit_array.slice(bytes, 0, size - 1)
  let assert Error(frame.Incomplete) = frame.decode(partial)
  let assert Error(frame.Incomplete) = frame.decode(<<1, 0>>)
}

pub fn bad_frame_end_is_malformed_test() {
  let assert Error(frame.Malformed(_)) = frame.decode(<<8, 0:16, 0:32, 0xAB>>)
}

pub fn protocol_header_is_detected_test() {
  let assert Error(frame.ProtocolHeader) =
    frame.decode(<<"AMQP":utf8, 0, 0, 9, 1>>)
}

pub fn bodies_are_split_at_frame_max_test() {
  let body = bit_array.concat(list.repeat(<<"x":utf8>>, 10_000))
  let frames =
    frame.content(
      1,
      method.BasicPublish("", "q", False, False),
      message.empty_properties(),
      body,
      4096,
    )
  let sizes =
    list.filter_map(frames, fn(f) {
      case f {
        frame.BodyFrame(_, payload) -> Ok(bit_array.byte_size(payload))
        _ -> Error(Nil)
      }
    })
  assert sizes == [4088, 4088, 1824]
}

pub fn empty_body_has_no_body_frames_test() {
  let frames =
    frame.content(
      1,
      method.BasicPublish("", "q", False, False),
      message.empty_properties(),
      <<>>,
      4096,
    )
  assert list.length(frames) == 2
}

pub fn properties_round_trip_test() {
  let props =
    message.Properties(
      content_type: Some("application/json"),
      content_encoding: None,
      headers: Some([#("a", table.Bool(False))]),
      delivery_mode: Some(2),
      priority: Some(5),
      correlation_id: Some("c-1"),
      reply_to: Some("amq.rabbitmq.reply-to"),
      expiration: Some("60000"),
      message_id: None,
      timestamp: Some(1),
      kind: Some("event"),
      user_id: None,
      app_id: Some("tests"),
      cluster_id: None,
    )
  let f = frame.HeaderFrame(1, 60, 12, props)
  let assert Ok(encoded) = frame.encode(f)
  let assert Ok(#(decoded, <<>>)) = frame.decode(encoded)
  assert decoded == f
}

fn decode_all(bits: BitArray, acc: List(frame.Frame)) -> List(frame.Frame) {
  case frame.decode(bits) {
    Ok(#(f, rest)) -> decode_all(rest, [f, ..acc])
    Error(_) -> list.reverse(acc)
  }
}

fn string_of(n: Int) -> String {
  let assert Ok(s) =
    bit_array.to_string(bit_array.concat(list.repeat(<<"a":utf8>>, n)))
  s
}

pub fn short_strings_round_trip_any_bytes_test() {
  let samples = [
    <<>>,
    <<"plain":utf8>>,
    <<"héllo wörld":utf8>>,
    <<0xFF, 0xFE>>,
    <<"r":utf8, 0xE9, "p":utf8>>,
    // A truncated multi-byte sequence.
    <<"a":utf8, 0xE2, 0x82>>,
    // The escape characters themselves, U+F7E9 and U+F780.
    <<0xEF, 0x9F, 0xA9, 0xEF, 0x9E, 0x80>>,
    <<0xEF, 0x9F>>,
    <<0x80, "x":utf8, 0xEF, 0x9E, 0x80, 0xC3>>,
  ]
  list.each(samples, fn(bytes) {
    let wire = <<{ bit_array.byte_size(bytes) }:size(8), bytes:bits>>
    let assert Ok(#(decoded, <<>>)) = codec.shortstr(wire)
    // Always a valid String.
    let assert Ok(_) = bit_array.to_string(<<decoded:utf8>>)
    let assert Ok(encoded) = codec.short_string(decoded)
    assert encoded == wire
  })
}

pub fn valid_utf8_is_left_alone_test() {
  let assert Ok(#("héllo", <<>>)) = codec.shortstr(<<6, "héllo":utf8>>)
  let assert Ok(#(odd, <<>>)) = codec.shortstr(<<3, "r":utf8, 0xE9, "p":utf8>>)
  assert odd == "r\u{F7E9}p"
}

pub fn short_string_limit_counts_wire_bytes_test() {
  // 255 escaped bytes are 765 bytes of String but 255 on the wire.
  let bytes = bit_array.concat(list.repeat(<<0xFF>>, 255))
  let assert Ok(#(decoded, <<>>)) = codec.shortstr(<<255, bytes:bits>>)
  let assert Ok(_) = codec.short_string(decoded)
}

pub fn integers_must_fit_their_field_test() {
  let assert Error(_) = codec.encode([codec.Short(65_536)])
  let assert Error(_) = codec.encode([codec.Octet(-1)])
  let assert Ok(<<255, 255>>) = codec.encode([codec.Short(65_535)])
}
