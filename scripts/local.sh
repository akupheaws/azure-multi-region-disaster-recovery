#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d)
api_pid=
web_pid=
api_port=${API_PORT:-8080}
web_port=${WEB_PORT:-3000}

cleanup() {
  if [ -n "$web_pid" ]; then kill "$web_pid" 2>/dev/null || true; fi
  if [ -n "$api_pid" ]; then kill "$api_pid" 2>/dev/null || true; fi
  rm -f "$scratch/fault"
  rmdir "$scratch"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

HOST=127.0.0.1 PORT="$api_port" CHECKOUT_STORE=memory LAB_INSTANCE=local-checkout \
  LAB_FAULT_FILE="$scratch/fault" node "$root/app/checkout-api/server.mjs" &
api_pid=$!
HOST=127.0.0.1 PORT="$web_port" CHECKOUT_API_ORIGIN="http://127.0.0.1:$api_port" \
  node "$root/app/storefront/server.mjs" &
web_pid=$!
printf 'Local storefront http://127.0.0.1:%s\n' "$web_port"
wait "$web_pid"
