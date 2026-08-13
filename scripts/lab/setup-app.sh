#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

# Creates the application database and a small table used by the failover
# tests. Everything here goes through the HAProxy writer, exactly like an
# application would, so no test ever hardcodes which node is the primary.

wait_for_leader
wait_for_streaming

leader="$(leader_name)"
echo "== Creating ${APP_DB} through the HAProxy writer (leader=${leader}) =="

if [ "$(psql_via_haproxy 5000 postgres -tAc "SELECT 1 FROM pg_database WHERE datname = '${APP_DB}';" || true)" != "1" ]; then
  psql_via_haproxy 5000 postgres -c "CREATE DATABASE ${APP_DB};"
fi

psql_via_haproxy 5000 "$APP_DB" <<SQL
CREATE TABLE IF NOT EXISTS public.ha_events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  marker text NOT NULL UNIQUE,
  created_at timestamptz NOT NULL DEFAULT now()
);
SQL

psql_via_haproxy 5000 "$APP_DB" -c \
  "INSERT INTO public.ha_events (marker) VALUES ('bootstrap')
   ON CONFLICT (marker) DO NOTHING;"

echo "Application database ready."
echo "  writer=haproxy:5000/${APP_DB}"
echo "  reader=haproxy:5001/${APP_DB}"
