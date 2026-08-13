#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

echo "== Compose =="
dc ps

echo
echo "== Patroni =="
leader="$(leader_name || true)"
echo "leader=${leader:-unknown}"
patronictl_on db1 list || patronictl_on db2 list || true

echo
echo "== Replication on the leader =="
if [ -n "${leader:-}" ]; then
  psql_on "$leader" postgres -c \
    "SELECT application_name, state, sync_state, write_lag, replay_lag FROM pg_stat_replication ORDER BY application_name;"
  psql_on "$leader" postgres -c \
    "SELECT slot_name, slot_type, active FROM pg_replication_slots ORDER BY slot_name;"
fi
