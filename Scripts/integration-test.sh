#!/bin/sh
# Runs the tests against a real PartyServer room.
#
# Starts the server in Tests/Integration/server with `wrangler dev`, runs the test suite with
# PARTYSOCKET_INTEGRATION_HOST set, and stops the server again. Needs Node.js.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
server="$root/Tests/Integration/server"
port=8799
log=$(mktemp)

cd "$server"
npm install --no-audit --no-fund --silent
npx wrangler dev --port "$port" >"$log" 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; rm -f "$log"' EXIT

attempts=0
until curl --silent --output /dev/null "http://127.0.0.1:$port/"; do
  attempts=$((attempts + 1))
  if [ "$attempts" -gt 60 ] || ! kill -0 "$pid" 2>/dev/null; then
    echo "The server did not start:" >&2
    cat "$log" >&2
    exit 1
  fi
  sleep 1
done

cd "$root"
PARTYSOCKET_INTEGRATION_HOST="127.0.0.1:$port" swift test --filter PartyServerIntegrationTests
