#!/bin/sh
# Test certificates for the TLS broker: a CA and a server certificate for
# `localhost` and 127.0.0.2, but not 127.0.0.1, which the tests rely on. Regenerated when missing; never used outside tests.
set -eu

dir=/docker/certs
[ -f "$dir/server.pem" ] && exit 0
mkdir -p "$dir" && cd "$dir"

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -subj "/CN=gamqp test CA" -keyout ca.key -out ca.pem
openssl req -newkey rsa:2048 -nodes \
  -subj "/CN=localhost" -keyout server.key -out server.csr
printf "subjectAltName=DNS:localhost,IP:127.0.0.2\n" > san.cnf
openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial \
  -days 3650 -extfile san.cnf -out server.pem
# The broker runs as another user.
chmod 644 ./*
