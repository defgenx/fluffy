//// Messages: the properties and payload carried by `basic` content.

import fluffy/amqp091/table.{type Table}
import gleam/int
import gleam/option.{type Option, None, Some}

/// Basic-class content properties. `None` fields are not sent.
pub type Properties {
  Properties(
    content_type: Option(String),
    content_encoding: Option(String),
    headers: Option(Table),
    /// 1 for transient, 2 for persistent.
    delivery_mode: Option(Int),
    priority: Option(Int),
    correlation_id: Option(String),
    reply_to: Option(String),
    /// Per-message TTL in milliseconds, written as a decimal string.
    expiration: Option(String),
    message_id: Option(String),
    /// Seconds since the Unix epoch.
    timestamp: Option(Int),
    kind: Option(String),
    user_id: Option(String),
    app_id: Option(String),
    cluster_id: Option(String),
  )
}

pub type Message {
  Message(properties: Properties, payload: BitArray)
}

pub fn empty_properties() -> Properties {
  Properties(
    content_type: None,
    content_encoding: None,
    headers: None,
    delivery_mode: None,
    priority: None,
    correlation_id: None,
    reply_to: None,
    expiration: None,
    message_id: None,
    timestamp: None,
    kind: None,
    user_id: None,
    app_id: None,
    cluster_id: None,
  )
}

/// A message with no properties set.
pub fn new(payload: BitArray) -> Message {
  Message(properties: empty_properties(), payload:)
}

/// A UTF-8 message with content type `text/plain`.
pub fn text(payload: String) -> Message {
  new(<<payload:utf8>>) |> content_type("text/plain")
}

pub fn content_type(message: Message, value: String) -> Message {
  Message(
    ..message,
    properties: Properties(..message.properties, content_type: Some(value)),
  )
}

pub fn content_encoding(message: Message, value: String) -> Message {
  Message(
    ..message,
    properties: Properties(..message.properties, content_encoding: Some(value)),
  )
}

pub fn headers(message: Message, value: Table) -> Message {
  Message(
    ..message,
    properties: Properties(..message.properties, headers: Some(value)),
  )
}

/// Asks the broker to write the message to disk (delivery mode 2).
pub fn persistent(message: Message) -> Message {
  Message(
    ..message,
    properties: Properties(..message.properties, delivery_mode: Some(2)),
  )
}

pub fn priority(message: Message, value: Int) -> Message {
  Message(
    ..message,
    properties: Properties(..message.properties, priority: Some(value)),
  )
}

pub fn correlation_id(message: Message, value: String) -> Message {
  Message(
    ..message,
    properties: Properties(..message.properties, correlation_id: Some(value)),
  )
}

pub fn reply_to(message: Message, value: String) -> Message {
  Message(
    ..message,
    properties: Properties(..message.properties, reply_to: Some(value)),
  )
}

/// Message TTL in milliseconds.
pub fn expiration(message: Message, milliseconds: Int) -> Message {
  Message(
    ..message,
    properties: Properties(
      ..message.properties,
      expiration: Some(int.to_string(milliseconds)),
    ),
  )
}

pub fn message_id(message: Message, value: String) -> Message {
  Message(
    ..message,
    properties: Properties(..message.properties, message_id: Some(value)),
  )
}

pub fn timestamp(message: Message, seconds: Int) -> Message {
  Message(
    ..message,
    properties: Properties(..message.properties, timestamp: Some(seconds)),
  )
}

pub fn kind(message: Message, value: String) -> Message {
  Message(
    ..message,
    properties: Properties(..message.properties, kind: Some(value)),
  )
}

pub fn user_id(message: Message, value: String) -> Message {
  Message(
    ..message,
    properties: Properties(..message.properties, user_id: Some(value)),
  )
}

pub fn app_id(message: Message, value: String) -> Message {
  Message(
    ..message,
    properties: Properties(..message.properties, app_id: Some(value)),
  )
}
