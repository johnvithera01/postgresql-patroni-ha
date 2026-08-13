#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../patroni/lib-patroni.sh
. "$SCRIPT_DIR/patroni/lib-patroni.sh"

failures=0
ok() { echo "OK: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

echo "== Patroni =="
echo "checked_at=$(date -Is)"
echo "hostname=$(hostname -s)"

if systemctl is-active --quiet patroni; then
  ok "patroni service active"
else
  fail "patroni service inactive"
fi

cluster_json="$(patroni_api "/cluster" 2>/dev/null || true)"
if [ -z "$cluster_json" ]; then
  fail "Patroni API /cluster unavailable"
else
  leader_count="$(printf '%s' "$cluster_json" | python3 -c 'import json,sys; data=json.load(sys.stdin); print(sum(1 for m in data.get("members", []) if m.get("role") == "leader"))')"
  if [ "$leader_count" = "1" ]; then
    ok "exactly one Patroni leader"
  else
    fail "leader_count=${leader_count}"
  fi
fi

if sudo -u "$POSTGRES_USER" pg_isready -d "$POSTGRES_DB" >/dev/null 2>&1; then
  role="$(pg_scalar "$POSTGRES_DB" "SELECT CASE WHEN pg_is_in_recovery() THEN 'standby' ELSE 'primary' END;")"
  echo "postgres_role=${role}"
  pg_command "$POSTGRES_DB" "SELECT slot_name, slot_type, active FROM pg_replication_slots ORDER BY slot_name;"

  if [ "$role" = "primary" ]; then
    pg_command "$POSTGRES_DB" "SELECT application_name, state, sync_state, write_lag, replay_lag FROM pg_stat_replication ORDER BY application_name;"

    sync_count="$(pg_scalar "$POSTGRES_DB" "SELECT count(*) FROM pg_stat_replication WHERE sync_state = 'sync' AND state = 'streaming';" || true)"
    if [ "${sync_count:-0}" -ge 1 ]; then
      ok "synchronous standby streaming"
    else
      fail "no synchronous standby streaming; writes will stall under synchronous_mode_strict"
    fi

    lag_bytes="$(replication_lag_bytes || echo 0)"
    echo "replication_lag_bytes=${lag_bytes}"
    if [ "${lag_bytes:-0}" -le "$MONITOR_MAX_LAG_BYTES" ]; then
      ok "replication lag within ${MONITOR_MAX_LAG_BYTES} bytes"
    else
      fail "replication lag ${lag_bytes} exceeds ${MONITOR_MAX_LAG_BYTES} bytes"
    fi
  fi
else
  fail "PostgreSQL not ready"
fi

if [ "$failures" -gt 0 ]; then
  exit 1
fi
