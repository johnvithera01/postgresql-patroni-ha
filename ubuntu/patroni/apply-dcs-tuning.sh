#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-patroni.sh
. "$SCRIPT_DIR/lib-patroni.sh"

require_root

tmp_file="$(mktemp)"
trap 'rm -f "$tmp_file"' EXIT

cat > "$tmp_file" <<EOF
ttl: 30
loop_wait: 10
retry_timeout: 10
maximum_lag_on_failover: 1048576
synchronous_mode: true
synchronous_mode_strict: true
postgresql:
  use_pg_rewind: true
  use_slots: true
  parameters:
    wal_level: replica
    hot_standby: "on"
    hot_standby_feedback: "on"
    max_connections: ${MAX_CONNECTIONS:-100}
    max_wal_senders: 20
    max_replication_slots: 20
    wal_keep_size: 512MB
    wal_compression: "on"
    checkpoint_completion_target: 0.9
    log_checkpoints: "on"
    log_lock_waits: "on"
    log_min_duration_statement: 1000
EOF

patronictl_wrap edit-config --apply "$tmp_file"
patronictl_wrap list
