//// TLS settings for `amqps` connections.

import gleam/option.{type Option, None, Some}

pub type TlsConfig {
  TlsConfig(
    /// Check the broker certificate and host name.
    verify: Bool,
    /// PEM bundle to trust instead of the operating system's CA store.
    ca_certificates_file: Option(String),
    /// Client certificate and key, for mutual TLS or the EXTERNAL mechanism.
    certificate_file: Option(String),
    key_file: Option(String),
    /// Name sent for SNI and checked against the certificate. Defaults to
    /// the host. An IP address is checked but not sent, as SNI has no IPs.
    server_name: Option(String),
  )
}

/// Verifies the broker against the system CA store.
pub fn verified() -> TlsConfig {
  TlsConfig(
    verify: True,
    ca_certificates_file: None,
    certificate_file: None,
    key_file: None,
    server_name: None,
  )
}

/// Encrypts without checking who is on the other end. Only for local testing.
pub fn unverified() -> TlsConfig {
  TlsConfig(..verified(), verify: False)
}

pub fn ca_certificates(config: TlsConfig, path: String) -> TlsConfig {
  TlsConfig(..config, ca_certificates_file: Some(path))
}

pub fn client_certificate(
  config: TlsConfig,
  certificate path: String,
  key key: String,
) -> TlsConfig {
  TlsConfig(..config, certificate_file: Some(path), key_file: Some(key))
}
