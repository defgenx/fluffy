#!/usr/bin/env bash
# Runs the whole suite against the brokers in docker-compose.yml.
# Extra arguments go to `gleam test`.
set -euo pipefail
cd "$(dirname "$0")/.."

docker compose up --detach --wait

export GAMQP_TEST_URI="amqp://guest:guest@localhost:${GAMQP_TEST_PORT:-5672}"
export GAMQP_TEST_TLS_URI="amqps://guest:guest@localhost:${GAMQP_TEST_TLS_PORT:-5671}"
export GAMQP_TEST_CA="$PWD/docker/certs/ca.pem"

gleam test "$@"
