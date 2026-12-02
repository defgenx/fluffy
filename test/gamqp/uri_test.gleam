import gamqp/amqp091/connection
import gamqp/amqp091/tls
import gleam/option.{None, Some}

pub fn defaults_test() {
  let assert Ok(config) = connection.from_uri("amqp://localhost")
  assert config == connection.default_config()
}

pub fn full_uri_test() {
  let assert Ok(config) =
    connection.from_uri(
      "amqps://us%40er:p%3Ass@broker.example.com:5999/prod%2Feu?heartbeat=15&connection_name=billing&auth_mechanism=AMQPLAIN",
    )
  assert config.host == "broker.example.com"
  assert config.port == 5999
  assert config.username == "us@er"
  assert config.password == "p:ss"
  assert config.virtual_host == "prod/eu"
  assert config.heartbeat == 15
  assert config.name == Some("billing")
  assert config.auth_mechanism == connection.AmqPlain
  assert config.tls == Some(tls.verified())
}

pub fn amqps_default_port_test() {
  let assert Ok(config) = connection.from_uri("amqps://broker")
  assert config.port == 5671
}

pub fn root_path_is_default_vhost_test() {
  let assert Ok(config) = connection.from_uri("amqp://localhost/")
  assert config.virtual_host == "/"
  assert config.tls == None
}

pub fn invalid_uris_test() {
  let assert Error(_) = connection.from_uri("http://localhost")
  let assert Error(_) = connection.from_uri("amqp://localhost?heartbeat=soon")
  let assert Error(_) =
    connection.from_uri("amqp://localhost?auth_mechanism=magic")
}

pub fn ipv6_host_test() {
  let assert Ok(config) = connection.from_uri("amqp://[::1]:5673/")
  assert config.host == "::1"
  assert config.port == 5673
}
