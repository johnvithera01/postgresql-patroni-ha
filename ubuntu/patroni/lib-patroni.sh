#!/usr/bin/env bash
set -euo pipefail

PATRONI_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib.sh
. "$PATRONI_SCRIPT_DIR/lib.sh"

: "${PATRONI_SCOPE:=pg-ha}"
: "${PATRONI_NAMESPACE:=/service}"
: "${PATRONI_NAME:=$(hostname -s)}"
: "${PATRONI_NODE_IP:=}"
: "${PATRONI_RESTAPI_PORT:=8008}"
: "${HAPROXY_WRITE_PORT:=5000}"
: "${HAPROXY_READ_PORT:=5001}"
: "${PATRONI_ETCD_PROTOCOL:=https}"
: "${PATRONI_BIN:=/opt/pg-patroni-ha/patroni-venv/bin/patroni}"
: "${PATRONICTL_BIN:=/opt/pg-patroni-ha/patroni-venv/bin/patronictl}"
: "${PATRONI_CONFIG:=/etc/patroni/patroni.yml}"
: "${PATRONI_VERSION_MIN:=4.1.0}"
: "${WATCHDOG_MODE:=required}"

require_file() {
  local path="$1"
  if [ ! -f "$path" ]; then
    echo "Arquivo obrigatorio ausente: ${path}" >&2
    exit 1
  fi
}

require_patroni_tls() {
  require_file "${ETCD_CA_CERT:?informe ETCD_CA_CERT}"
  require_file "${ETCD_CLIENT_CERT:?informe ETCD_CLIENT_CERT}"
  require_file "${ETCD_CLIENT_KEY:?informe ETCD_CLIENT_KEY}"
}

etcdctl_wrap() {
  ETCDCTL_API=3 etcdctl \
    --endpoints="${ETCD_ENDPOINTS:?informe ETCD_ENDPOINTS}" \
    --cacert="${ETCD_CA_CERT:?informe ETCD_CA_CERT}" \
    --cert="${ETCD_CLIENT_CERT:?informe ETCD_CLIENT_CERT}" \
    --key="${ETCD_CLIENT_KEY:?informe ETCD_CLIENT_KEY}" \
    "$@"
}

patronictl_wrap() {
  "$PATRONICTL_BIN" -c "$PATRONI_CONFIG" "$@"
}

patroni_api() {
  local path="$1"
  curl --fail --silent --show-error \
    --user "${PATRONI_RESTAPI_USER:?informe PATRONI_RESTAPI_USER}:${PATRONI_RESTAPI_PASSWORD:?informe PATRONI_RESTAPI_PASSWORD}" \
    "http://${PATRONI_NODE_IP:-127.0.0.1}:${PATRONI_RESTAPI_PORT}${path}"
}

require_patroni_version() {
  local version
  version="$("$PATRONICTL_BIN" version 2>/dev/null | awk '{print $NF}' | tail -n 1 || true)"
  if [ -z "$version" ]; then
    echo "Nao foi possivel detectar versao do Patroni." >&2
    exit 1
  fi
  python3 - "$version" "$PATRONI_VERSION_MIN" <<'PY'
import sys

def norm(value):
    return tuple(int(part) for part in value.split(".")[:3])

if norm(sys.argv[1]) < norm(sys.argv[2]):
    raise SystemExit(1)
PY
}
