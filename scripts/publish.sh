#!/usr/bin/env bash
# Publishes the version in gleam.toml to Hex unless it is already there.
# Needs HEXPM_API_KEY.
set -uo pipefail
cd "$(dirname "$0")/.."

version=$(sed -n 's/^version = "\(.*\)"/\1/p' gleam.toml)
if curl -sf "https://hex.pm/api/packages/gamqp/releases/$version" > /dev/null; then
  echo "gamqp $version is already on Hex"
  exit 0
fi
if [ -z "${HEXPM_API_KEY:-}" ]; then
  echo "::error::the HEXPM_API_KEY secret is not set"
  exit 1
fi

# gleam publish asks this for 0.x versions, and --yes does not answer it.
# It also exits 0 when it decides not to publish, so read its output.
echo "I am not using semantic versioning" | gleam publish --yes 2>&1 | tee publish.log
status=${PIPESTATUS[1]}

# Releases published with a key wait for approval on hex.pm and stay invisible
# until then. A second attempt while one waits is refused.
if grep -q '"staged_release"' publish.log; then
  echo "::warning::gamqp $version is already waiting for approval on hex.pm (Dashboard > Staged releases)"
  exit 0
fi
if [ "$status" -ne 0 ] || ! grep -q "Published package" publish.log; then
  echo "::error::gamqp $version was not published"
  exit 1
fi
echo "::notice::gamqp $version is staged; approve it on hex.pm (Dashboard > Staged releases) to make it public"
