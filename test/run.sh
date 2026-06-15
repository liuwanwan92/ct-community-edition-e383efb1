#!/bin/bash
# Run the health-check test suite. Requires bats-core (npm install -g bats).
set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if ! command -v bats >/dev/null 2>&1; then
  echo "bats not found. Install it with:  npm install -g bats" >&2
  echo "(see https://github.com/bats-core/bats-core)" >&2
  exit 127
fi
exec bats "$DIR"/*.bats
