#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-patroni.sh
. "$SCRIPT_DIR/lib-patroni.sh"

echo "== Patroni =="
systemctl status patroni --no-pager || true
echo
patronictl_wrap list || true
echo
echo "== API local =="
patroni_api "/" || true
echo
echo "== PostgreSQL replication =="
if sudo -u "$POSTGRES_USER" pg_isready -d "$POSTGRES_DB" >/dev/null 2>&1; then
  pg_command "$POSTGRES_DB" "SELECT pg_is_in_recovery();"
  pg_command "$POSTGRES_DB" "SELECT slot_name, slot_type, active FROM pg_replication_slots ORDER BY slot_name;"
  pg_command "$POSTGRES_DB" "SELECT application_name, state, sync_state, write_lag, replay_lag FROM pg_stat_replication ORDER BY application_name;"
fi
