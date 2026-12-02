//// Connections to an AMQP 0-9-1 broker.
////
//// A connection belongs to the process that opened it: when that process
//// exits, for any reason, the connection is closed. Open it in the process
//// that should own it, or pass it on with `give_away`. Losing the connection does
//// not crash your process; calls start returning errors and consumers
//// receive `Cancelled`. Monitor `pid(connection)` to reconnect.

import gamqp/amqp091/core.{type AmqpError}
import gamqp/amqp091/event
import gamqp/amqp091/internal/client
import gamqp/amqp091/table.{type Table}
import gamqp/amqp091/tls.{type TlsConfig}
import gleam/erlang/process.{type Pid, type Subject}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/uri

pub type Connection =
  client.Connection

pub type AuthMechanism {
  /// Username and password, the broker default.
  Plain
  AmqPlain
  /// Authenticate with the TLS client certificate.
  External
}

pub type Config {
  Config(
    host: String,
    port: Int,
    username: String,
    password: String,
    virtual_host: String,
    auth_mechanism: AuthMechanism,
    tls: Option(TlsConfig),
    /// Seconds. 0 lets the broker decide.
    heartbeat: Int,
    /// Largest frame in bytes. 0 lets the broker decide.
    frame_max: Int,
    /// Most channels open at once. 0 lets the broker decide.
    channel_max: Int,
    /// Milliseconds allowed for the TCP/TLS connect and the AMQP handshake.
    connection_timeout: Int,
    /// Milliseconds to wait for the broker to answer a method.
    call_timeout: Int,
    /// Shown in the RabbitMQ management UI.
    name: Option(String),
  )
}

/// `guest:guest@localhost:5672`, vhost `/`, 60 second heartbeat.
pub fn default_config() -> Config {
  Config(
    host: "localhost",
    port: 5672,
    username: "guest",
    password: "guest",
    virtual_host: "/",
    auth_mechanism: Plain,
    tls: None,
    heartbeat: 60,
    frame_max: 131_072,
    channel_max: 2047,
    connection_timeout: 30_000,
    call_timeout: 30_000,
    name: None,
  )
}

/// Parses an `amqp://` or `amqps://` URI as RabbitMQ documents them, e.g.
/// `amqps://user:secret@broker.example.com/production?heartbeat=30`.
///
/// Supported query parameters: `heartbeat`, `frame_max`, `channel_max`,
/// `connection_timeout` (ms), `auth_mechanism` and `connection_name`.
pub fn from_uri(value: String) -> Result(Config, String) {
  use parsed <- result.try(
    uri.parse(value) |> result.replace_error("not a valid URI: " <> value),
  )
  let defaults = default_config()
  use #(tls, default_port) <- result.try(case parsed.scheme {
    Some("amqp") -> Ok(#(None, 5672))
    Some("amqps") -> Ok(#(Some(tls.verified()), 5671))
    _ -> Error("the scheme must be amqp or amqps")
  })
  use #(username, password) <- result.try(case parsed.userinfo {
    None -> Ok(#(defaults.username, defaults.password))
    Some(info) ->
      case string.split_once(info, ":") {
        Ok(#(user, pass)) -> {
          use user <- result.try(decode(user))
          use pass <- result.map(decode(pass))
          #(user, pass)
        }
        Error(Nil) -> decode(info) |> result.map(fn(user) { #(user, "") })
      }
  })
  use virtual_host <- result.try(case parsed.path {
    "" | "/" -> Ok("/")
    "/" <> vhost -> decode(vhost)
    other -> Error("unexpected path " <> other)
  })
  let config =
    Config(
      ..defaults,
      host: case parsed.host {
        None | Some("") -> defaults.host
        // IPv6 literals come bracketed in URIs.
        Some("[" <> rest) -> string.replace(rest, "]", "")
        Some(host) -> host
      },
      port: option.unwrap(parsed.port, default_port),
      username:,
      password:,
      virtual_host:,
      tls:,
    )
  case parsed.query {
    None -> Ok(config)
    Some(query) -> {
      use params <- result.try(
        uri.parse_query(query) |> result.replace_error("invalid query string"),
      )
      list.try_fold(params, config, apply_param)
    }
  }
}

fn decode(value: String) -> Result(String, String) {
  uri.percent_decode(value)
  |> result.replace_error("invalid escape in " <> value)
}

fn apply_param(
  config: Config,
  param: #(String, String),
) -> Result(Config, String) {
  let number = fn(set) {
    case int.parse(param.1) {
      Ok(n) if n >= 0 -> Ok(set(n))
      _ -> Error(param.0 <> " must be a positive integer")
    }
  }
  case param.0 {
    "heartbeat" -> number(fn(n) { Config(..config, heartbeat: n) })
    "frame_max" -> number(fn(n) { Config(..config, frame_max: n) })
    "channel_max" -> number(fn(n) { Config(..config, channel_max: n) })
    "connection_timeout" ->
      number(fn(n) { Config(..config, connection_timeout: n) })
    "connection_name" -> Ok(Config(..config, name: Some(param.1)))
    "auth_mechanism" ->
      case string.lowercase(param.1) {
        "plain" -> Ok(Config(..config, auth_mechanism: Plain))
        "amqplain" -> Ok(Config(..config, auth_mechanism: AmqPlain))
        "external" -> Ok(Config(..config, auth_mechanism: External))
        other -> Error("unknown auth mechanism " <> other)
      }
    // Unknown parameters are ignored, as other clients do.
    _ -> Ok(config)
  }
}

/// Connects and runs the AMQP handshake.
pub fn open(config: Config) -> Result(Connection, AmqpError) {
  client.open(client.Settings(
    host: config.host,
    port: config.port,
    username: config.username,
    password: config.password,
    virtual_host: config.virtual_host,
    mechanism: case config.auth_mechanism {
      Plain -> client.Plain
      AmqPlain -> client.AmqPlain
      External -> client.External
    },
    tls: config.tls,
    heartbeat: config.heartbeat,
    frame_max: config.frame_max,
    channel_max: config.channel_max,
    connection_timeout: config.connection_timeout,
    call_timeout: config.call_timeout,
    name: config.name,
  ))
}

/// Closes every channel and the connection. Closing twice is fine.
pub fn close(connection: Connection) -> Result(Nil, AmqpError) {
  client.close(connection)
}

/// Makes `to` the owner: the connection now closes when that process
/// exits, and no longer when the previous owner does. For a connection
/// opened by a short-lived setup process and used by a long-lived one.
pub fn give_away(connection: Connection, to to: Pid) -> Result(Nil, AmqpError) {
  client.give_away(connection, to)
}

/// The connection process, for monitoring.
pub fn pid(connection: Connection) -> Pid {
  connection.pid
}

pub fn is_open(connection: Connection) -> Bool {
  process.is_alive(connection.pid)
}

/// What the broker said about itself: `product`, `version`, `capabilities`...
pub fn server_properties(connection: Connection) -> Table {
  connection.server_properties
}

/// Values agreed during the handshake.
pub fn frame_max(connection: Connection) -> Int {
  connection.frame_max
}

pub fn channel_max(connection: Connection) -> Int {
  connection.channel_max
}

pub fn heartbeat(connection: Connection) -> Int {
  connection.heartbeat
}

/// Sends `Blocked`/`Unblocked` to `subject` whenever the broker stops or
/// resumes accepting publishes on this connection.
pub fn on_blocked(
  connection: Connection,
  subject: Subject(event.Blocked),
) -> Nil {
  client.add_blocked_listener(connection, subject)
}

/// Replaces the credentials of a live connection, typically an expiring
/// OAuth 2 token on RabbitMQ.
pub fn update_secret(
  connection: Connection,
  secret: String,
  reason: String,
) -> Result(Nil, AmqpError) {
  client.update_secret(connection, secret, reason)
}
