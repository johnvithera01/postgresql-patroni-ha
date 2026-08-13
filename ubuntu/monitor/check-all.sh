#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

role="${NODE_ROLE:-unknown}"

echo "== pg-patroni-ha monitor =="
echo "node_role=${role}"

case "$role" in
  patroni)
    "$SCRIPT_DIR/monitor/check-etcd.sh"
    "$SCRIPT_DIR/monitor/check-patroni-cluster.sh"
    exec "$SCRIPT_DIR/monitor/check-vip.sh"
    ;;
  witness)
    exec "$SCRIPT_DIR/monitor/check-etcd.sh"
    ;;
  *)
    echo "Unknown NODE_ROLE: ${role}" >&2
    echo "Use patroni or witness." >&2
    exit 1
    ;;
esac
