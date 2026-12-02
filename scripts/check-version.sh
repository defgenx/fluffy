#!/usr/bin/env bash
# The version lives in gleam.toml and in src/gamqp.gleam; they must agree.
set -euo pipefail
cd "$(dirname "$0")/.."

toml=$(sed -n 's/^version = "\(.*\)"/\1/p' gleam.toml)
code=$(sed -n 's/^pub const version = "\(.*\)"/\1/p' src/gamqp.gleam)
if [ "$toml" != "$code" ]; then
  echo "::error::gleam.toml has $toml but src/gamqp.gleam has $code"
  exit 1
fi
echo "$toml"
