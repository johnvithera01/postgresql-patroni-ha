#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-patroni.sh
. "$SCRIPT_DIR/lib-patroni.sh"

require_root
require_file "$PATRONI_CONFIG"

if [ -s "${PGDATA}/PG_VERSION" ]; then
  echo "PGDATA ${PGDATA} ja existe; use reinit-member.sh se quiser reconstruir este membro." >&2
  exit 1
fi

echo "== Iniciando replica Patroni =="
systemctl start patroni
sleep 5
systemctl is-active --quiet patroni
patronictl_wrap list
