//// Encoding and decoding of AMQP 0-9-1 primitive domains and field tables.

import gamqp/amqp091/table.{type FieldValue, type Table}
import gleam/bit_array
import gleam/int
import gleam/list
import gleam/result

/// One argument of a method or content header, in wire order.
pub type Field {
  Octet(Int)
  Short(Int)
  Long(Int)
  LongLong(Int)
  ShortStr(String)
  LongStr(BitArray)
  /// Consecutive bit arguments, packed least significant bit first.
  Bits(List(Bool))
  FieldTable(Table)
}

/// A decoder consumes a prefix of its input and returns the remainder.
pub type Decoded(a) =
  Result(#(a, BitArray), Nil)

pub fn encode(fields: List(Field)) -> Result(BitArray, String) {
  list.try_fold(fields, <<>>, fn(acc, field) {
    use bits <- result.map(encode_field(field))
    <<acc:bits, bits:bits>>
  })
}

fn encode_field(field: Field) -> Result(BitArray, String) {
  case field {
    Octet(v) -> unsigned(v, 8)
    Short(v) -> unsigned(v, 16)
    Long(v) -> unsigned(v, 32)
    LongLong(v) -> unsigned(v, 64)
    ShortStr(s) -> short_string(s)
    LongStr(b) -> Ok(long_string(b))
    Bits(bits) -> Ok(<<pack_bits(bits, 0, 0):size(8)>>)
    FieldTable(t) -> encode_table(t)
  }
}

/// Refuses values that would silently wrap around on the wire.
fn unsigned(v: Int, bits: Int) -> Result(BitArray, String) {
  case v >= 0 && v < int.bitwise_shift_left(1, bits) {
    True -> Ok(<<v:size(bits)>>)
    False ->
      Error(
        int.to_string(v)
        <> " does not fit in an unsigned "
        <> int.to_string(bits)
        <> "-bit field",
      )
  }
}

pub fn short_string(s: String) -> Result(BitArray, String) {
  let b = unescape_bytes(s)
  case bit_array.byte_size(b) {
    n if n <= 255 -> Ok(<<n:size(8), b:bits>>)
    n ->
      Error(
        "short string is " <> int.to_string(n) <> " bytes, limit is 255: " <> s,
      )
  }
}

pub fn long_string(b: BitArray) -> BitArray {
  <<bit_array.byte_size(b):size(32), b:bits>>
}

fn pack_bits(bits: List(Bool), index: Int, acc: Int) -> Int {
  case bits {
    [] -> acc
    [True, ..rest] ->
      pack_bits(rest, index + 1, acc + int.bitwise_shift_left(1, index))
    [False, ..rest] -> pack_bits(rest, index + 1, acc)
  }
}

pub fn encode_table(t: Table) -> Result(BitArray, String) {
  use body <- result.map(table_entries(t))
  long_string(body)
}

/// A table's entries without the leading size, as AMQPLAIN credentials need.
pub fn table_entries(t: Table) -> Result(BitArray, String) {
  list.try_fold(t, <<>>, fn(acc, entry) {
    let #(name, value) = entry
    use name <- result.try(short_string(name))
    use value <- result.map(encode_value(value))
    <<acc:bits, name:bits, value:bits>>
  })
}

fn encode_value(value: FieldValue) -> Result(BitArray, String) {
  case value {
    table.Bool(True) -> Ok(<<"t":utf8, 1:size(8)>>)
    table.Bool(False) -> Ok(<<"t":utf8, 0:size(8)>>)
    table.Int8(v) -> Ok(<<"b":utf8, v:size(8)>>)
    table.UInt8(v) -> Ok(<<"B":utf8, v:size(8)>>)
    table.Int16(v) -> Ok(<<"s":utf8, v:size(16)>>)
    table.UInt16(v) -> Ok(<<"u":utf8, v:size(16)>>)
    table.Int32(v) -> Ok(<<"I":utf8, v:size(32)>>)
    table.UInt32(v) -> Ok(<<"i":utf8, v:size(32)>>)
    table.Int64(v) -> Ok(<<"l":utf8, v:size(64)>>)
    table.Float32(v) -> Ok(<<"f":utf8, v:float-size(32)>>)
    table.Float64(v) -> Ok(<<"d":utf8, v:float-size(64)>>)
    table.Decimal(scale, v) -> Ok(<<"D":utf8, scale:size(8), v:size(32)>>)
    table.LongString(s) -> Ok(<<"S":utf8, long_string(<<s:utf8>>):bits>>)
    table.Bytes(b) -> Ok(<<"x":utf8, long_string(b):bits>>)
    table.Timestamp(v) -> Ok(<<"T":utf8, v:size(64)>>)
    table.Void -> Ok(<<"V":utf8>>)
    table.Table(t) -> {
      use b <- result.map(encode_table(t))
      <<"F":utf8, b:bits>>
    }
    table.Array(values) -> {
      use body <- result.map(
        list.try_fold(values, <<>>, fn(acc, v) {
          use b <- result.map(encode_value(v))
          <<acc:bits, b:bits>>
        }),
      )
      <<"A":utf8, long_string(body):bits>>
    }
  }
}

// Decoders --------------------------------------------------------------------

pub fn octet(bits: BitArray) -> Decoded(Int) {
  case bits {
    <<v:size(8), rest:bytes>> -> Ok(#(v, rest))
    _ -> Error(Nil)
  }
}

pub fn short(bits: BitArray) -> Decoded(Int) {
  case bits {
    <<v:size(16), rest:bytes>> -> Ok(#(v, rest))
    _ -> Error(Nil)
  }
}

pub fn long(bits: BitArray) -> Decoded(Int) {
  case bits {
    <<v:size(32), rest:bytes>> -> Ok(#(v, rest))
    _ -> Error(Nil)
  }
}

pub fn longlong(bits: BitArray) -> Decoded(Int) {
  case bits {
    <<v:size(64), rest:bytes>> -> Ok(#(v, rest))
    _ -> Error(Nil)
  }
}

/// Short strings are plain octets on the wire. Bytes that are not UTF-8 are
/// kept as escape characters (see `gamqp_ffi:escape_bytes/1`) so the value
/// is a real String and still encodes back to the same bytes.
pub fn shortstr(bits: BitArray) -> Decoded(String) {
  case bits {
    <<n:size(8), s:bytes-size(n), rest:bytes>> -> Ok(#(escape_bytes(s), rest))
    _ -> Error(Nil)
  }
}

@external(erlang, "gamqp_ffi", "escape_bytes")
fn escape_bytes(bytes: BitArray) -> String

@external(erlang, "gamqp_ffi", "unescape_bytes")
fn unescape_bytes(string: String) -> BitArray

pub fn longstr(bits: BitArray) -> Decoded(BitArray) {
  case bits {
    <<n:size(32), s:bytes-size(n), rest:bytes>> -> Ok(#(s, rest))
    _ -> Error(Nil)
  }
}

/// Decodes an octet of packed bits; `count` is how many are meaningful.
pub fn bits(bits: BitArray, count: Int) -> Decoded(List(Bool)) {
  use #(v, rest) <- result.map(octet(bits))
  #(unpack_bits(v, 0, count, []), rest)
}

fn unpack_bits(v: Int, i: Int, count: Int, acc: List(Bool)) -> List(Bool) {
  case i >= count {
    True -> list.reverse(acc)
    False -> {
      let set = int.bitwise_and(int.bitwise_shift_right(v, i), 1) == 1
      unpack_bits(v, i + 1, count, [set, ..acc])
    }
  }
}

pub fn bit(bits: BitArray) -> Decoded(Bool) {
  case bits {
    <<v:size(8), rest:bytes>> -> Ok(#(int.bitwise_and(v, 1) == 1, rest))
    _ -> Error(Nil)
  }
}

pub fn field_table(bits: BitArray) -> Decoded(Table) {
  use #(body, rest) <- result.try(longstr(bits))
  use t <- result.map(entries(body, []))
  #(t, rest)
}

/// Decodes a table's entries when its size prefix has already been removed.
pub fn entries(bits: BitArray, acc: Table) -> Result(Table, Nil) {
  case bits {
    <<>> -> Ok(list.reverse(acc))
    _ -> {
      use #(name, rest) <- result.try(shortstr(bits))
      use #(value, rest) <- result.try(field_value(rest))
      entries(rest, [#(name, value), ..acc])
    }
  }
}

fn field_value(bits: BitArray) -> Decoded(FieldValue) {
  case bits {
    <<"t":utf8, v:size(8), rest:bytes>> -> Ok(#(table.Bool(v != 0), rest))
    <<"b":utf8, v:signed-size(8), rest:bytes>> -> Ok(#(table.Int8(v), rest))
    <<"B":utf8, v:size(8), rest:bytes>> -> Ok(#(table.UInt8(v), rest))
    <<"s":utf8, v:signed-size(16), rest:bytes>>
    | <<"U":utf8, v:signed-size(16), rest:bytes>> -> Ok(#(table.Int16(v), rest))
    <<"u":utf8, v:size(16), rest:bytes>> -> Ok(#(table.UInt16(v), rest))
    <<"I":utf8, v:signed-size(32), rest:bytes>> -> Ok(#(table.Int32(v), rest))
    <<"i":utf8, v:size(32), rest:bytes>> -> Ok(#(table.UInt32(v), rest))
    <<"l":utf8, v:signed-size(64), rest:bytes>>
    | <<"L":utf8, v:signed-size(64), rest:bytes>> -> Ok(#(table.Int64(v), rest))
    <<"f":utf8, v:float-size(32), rest:bytes>> -> Ok(#(table.Float32(v), rest))
    <<"d":utf8, v:float-size(64), rest:bytes>> -> Ok(#(table.Float64(v), rest))
    <<"D":utf8, scale:size(8), v:signed-size(32), rest:bytes>> ->
      Ok(#(table.Decimal(scale, v), rest))
    <<"T":utf8, v:size(64), rest:bytes>> -> Ok(#(table.Timestamp(v), rest))
    <<"V":utf8, rest:bytes>> -> Ok(#(table.Void, rest))
    <<"S":utf8, rest:bytes>> -> {
      use #(b, rest) <- result.map(longstr(rest))
      case bit_array.to_string(b) {
        Ok(s) -> #(table.LongString(s), rest)
        Error(Nil) -> #(table.Bytes(b), rest)
      }
    }
    <<"x":utf8, rest:bytes>> -> {
      use #(b, rest) <- result.map(longstr(rest))
      #(table.Bytes(b), rest)
    }
    <<"F":utf8, rest:bytes>> -> {
      use #(t, rest) <- result.map(field_table(rest))
      #(table.Table(t), rest)
    }
    <<"A":utf8, rest:bytes>> -> {
      use #(body, rest) <- result.try(longstr(rest))
      use values <- result.map(array_values(body, []))
      #(table.Array(values), rest)
    }
    _ -> Error(Nil)
  }
}

fn array_values(
  bits: BitArray,
  acc: List(FieldValue),
) -> Result(List(FieldValue), Nil) {
  case bits {
    <<>> -> Ok(list.reverse(acc))
    _ -> {
      use #(v, rest) <- result.try(field_value(bits))
      array_values(rest, [v, ..acc])
    }
  }
}
