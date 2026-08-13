#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../patroni/lib-patroni.sh
. "$SCRIPT_DIR/patroni/lib-patroni.sh"

require_patroni_tls

echo "== etcd =="
echo "checked_at=$(date -Is)"
echo "hostname=$(hostname -s)"

etcdctl_wrap endpoint health
etcdctl_wrap endpoint status --write-out=table
etcdctl_wrap alarm list
