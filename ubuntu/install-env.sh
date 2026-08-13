#!/usr/bin/env bash
set -euo pipefail

require_root() {
  if [ "$(id -u)" -ne 0 ]; then
    echo "Run as root or with sudo." >&2
    exit 1
  fi
}

usage() {
  cat <<EOF
Uso: sudo $0 <env-file>

Copia o arquivo de ambiente para /etc/pg-patroni-ha/env
e ajusta permissoes para uso pelos scripts Ubuntu.

Exemplo:
  sudo $0 ./env.local
EOF
}

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  usage
  exit 0
fi

ENV_SOURCE="${1:?informe o arquivo env}"
require_root

install -d -m 0750 /etc/pg-patroni-ha
install -m 0640 "$ENV_SOURCE" /etc/pg-patroni-ha/env

echo "Ambiente instalado em /etc/pg-patroni-ha/env"
