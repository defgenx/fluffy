//// TLS tests. They run only when GAMQP_TEST_TLS_URI points to a TLS listener
//// whose certificate, from the CA in GAMQP_TEST_CA, names `localhost` and
//// 127.0.0.2 only (see docker/generate-certs.sh).

import gamqp/amqp091/connection
import gamqp/amqp091/core
import gamqp/amqp091/tls
import gleam/option.{Some}

@external(erlang, "gamqp_test_ffi", "getenv")
fn getenv(name: String) -> Result(String, Nil)

fn with_tls_broker(test_body: fn(connection.Config, String) -> a) -> Nil {
  case getenv("GAMQP_TEST_TLS_URI"), getenv("GAMQP_TEST_CA") {
    Ok(uri), Ok(ca) -> {
      let assert Ok(config) = connection.from_uri(uri)
      let _ = test_body(config, ca)
      Nil
    }
    _, _ -> Nil
  }
}

fn trusting(config: connection.Config, ca: String) -> connection.Config {
  connection.Config(
    ..config,
    tls: Some(tls.verified() |> tls.ca_certificates(ca)),
  )
}

pub fn verified_connection_test() {
  use config, ca <- with_tls_broker
  let assert Ok(conn) = connection.open(trusting(config, ca))
  let assert Ok(Nil) = connection.close(conn)
}

pub fn unknown_ca_is_rejected_test() {
  use config, _ <- with_tls_broker
  let assert Error(core.ConnectionFailed(_)) =
    connection.open(connection.Config(..config, tls: Some(tls.verified())))
}

pub fn wrong_server_name_is_rejected_test() {
  use config, ca <- with_tls_broker
  let assert Some(t) = trusting(config, ca).tls
  let config =
    connection.Config(
      ..config,
      tls: Some(tls.TlsConfig(..t, server_name: Some("other.example"))),
    )
  let assert Error(core.ConnectionFailed(_)) = connection.open(config)
}

pub fn ip_address_is_checked_against_the_certificate_test() {
  use config, ca <- with_tls_broker
  let config = trusting(connection.Config(..config, host: "127.0.0.1"), ca)
  // The certificate only names localhost.
  let assert Error(core.ConnectionFailed(_)) = connection.open(config)
  let assert Some(t) = config.tls
  let assert Ok(conn) =
    connection.open(
      connection.Config(
        ..config,
        tls: Some(tls.TlsConfig(..t, server_name: Some("localhost"))),
      ),
    )
  let assert Ok(Nil) = connection.close(conn)
}

pub fn unverified_connection_test() {
  use config, _ <- with_tls_broker
  let assert Ok(conn) =
    connection.open(connection.Config(..config, tls: Some(tls.unverified())))
  let assert Ok(Nil) = connection.close(conn)
}

pub fn ip_server_name_is_checked_test() {
  use config, ca <- with_tls_broker
  let assert Some(t) = trusting(config, ca).tls
  let named = fn(name) {
    connection.Config(
      ..config,
      tls: Some(tls.TlsConfig(..t, server_name: Some(name))),
    )
  }
  // The certificate names 127.0.0.2 but not 127.0.0.1.
  let assert Error(core.ConnectionFailed(_)) =
    connection.open(named("127.0.0.1"))
  let assert Ok(conn) = connection.open(named("127.0.0.2"))
  let assert Ok(Nil) = connection.close(conn)
}
