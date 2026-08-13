#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-patroni.sh
. "$SCRIPT_DIR/lib-patroni.sh"

require_root

if [ "${NODE_ROLE:-}" != "witness" ]; then
  echo "NODE_ROLE deve ser witness neste servidor." >&2
  exit 1
fi

echo "== Configurando witness etcd =="
"$SCRIPT_DIR/setup-etcd.sh"

echo "Witness pronto. Este servidor nao deve receber PostgreSQL, Patroni, HAProxy ou Keepalived."
