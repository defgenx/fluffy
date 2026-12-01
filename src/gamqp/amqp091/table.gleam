//// AMQP field tables, used for arguments, headers and broker properties.
////
//// Type tags follow RabbitMQ's dialect of AMQP 0-9-1 (the spec's errata),
//// which is what every mainstream broker and client speaks.

import gleam/list

/// An ordered list of named values. Order is preserved on the wire.
pub type Table =
  List(#(String, FieldValue))

pub type FieldValue {
  Bool(Bool)
  Int8(Int)
  UInt8(Int)
  Int16(Int)
  UInt16(Int)
  Int32(Int)
  UInt32(Int)
  Int64(Int)
  Float32(Float)
  Float64(Float)
  /// `value` scaled down by 10^`scale`.
  Decimal(scale: Int, value: Int)
  LongString(String)
  /// A long string whose bytes are not valid UTF-8, or the `x` byte array type.
  Bytes(BitArray)
  Array(List(FieldValue))
  /// Seconds since the Unix epoch.
  Timestamp(Int)
  Table(Table)
  Void
}

/// Returns the first value stored under `key`.
pub fn get(table: Table, key: String) -> Result(FieldValue, Nil) {
  list.key_find(table, key)
}

/// Replaces the value stored under `key`, appending it when absent.
pub fn put(table: Table, key: String, value: FieldValue) -> Table {
  list.key_set(table, key, value)
}
