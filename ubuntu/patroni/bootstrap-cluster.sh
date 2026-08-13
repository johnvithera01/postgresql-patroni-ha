#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-patroni.sh
. "$SCRIPT_DIR/lib-patroni.sh"

require_root
require_file "$PATRONI_CONFIG"

if [ -s "${PGDATA}/PG_VERSION" ]; then
  echo "PGDATA ${PGDATA} ja possui um cluster. Para instalacao limpa, restaure backup antes de iniciar Patroni." >&2
  echo "Se for intencional, inicie patroni manualmente apos revisar patroni.yml." >&2
  exit 1
fi

echo "== Iniciando primeiro no Patroni =="
systemctl start patroni
sleep 5
systemctl is-active --quiet patroni

echo "== Status do cluster =="
patronictl_wrap list
