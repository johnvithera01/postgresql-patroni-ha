#!/usr/bin/env bash
set -euo pipefail

UBUNTU_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ -r /etc/pg-patroni-ha/env ]; then
  set -a
  # shellcheck disable=SC1091
  . /etc/pg-patroni-ha/env
  set +a
elif [ -f "$UBUNTU_SCRIPT_DIR/env.local" ]; then
  set -a
  # shellcheck disable=SC1091
  . "$UBUNTU_SCRIPT_DIR/env.local"
  set +a
fi

: "${PG_VERSION:=17}"
: "${PG_CLUSTER:=main}"
: "${PGDATA:=/var/lib/postgresql/${PG_VERSION}/${PG_CLUSTER}}"
: "${POSTGRES_USER:=postgres}"
: "${POSTGRES_DB:=appdb}"
: "${MONITOR_MAX_LAG_BYTES:=16777216}"

# Debian's own postgresql unit. Patroni takes the cluster over, so this is only
# used to disable the packaged service.
pg_service() {
  if [ -n "${PG_SERVICE_UNIT:-}" ]; then
    echo "$PG_SERVICE_UNIT"
    return 0
  fi
  echo "postgresql@${PG_VERSION}-${PG_CLUSTER}"
}

require_root() {
  if [ "$(id -u)" -ne 0 ]; then
    echo "Run as root or with sudo." >&2
    exit 1
  fi
}

validate_host() {
  local value="$1"
  local label="$2"
  if [[ ! "$value" =~ ^[A-Za-z0-9_.:-]+$ ]]; then
    echo "${label} invalido: ${value}" >&2
    exit 1
  fi
}

validate_cidr() {
  local value="$1"
  local label="$2"
  if ! python3 - "$value" <<'PY'
import ipaddress
import sys

try:
    ipaddress.ip_network(sys.argv[1], strict=False)
except ValueError:
    raise SystemExit(1)
PY
  then
    echo "${label} deve ser um CIDR IPv4/IPv6 valido: ${value}" >&2
    exit 1
  fi
}

pg_scalar() {
  local database="${1:-$POSTGRES_DB}"
  shift
  sudo -u "$POSTGRES_USER" psql -v ON_ERROR_STOP=1 -d "$database" -tAc "$*"
}

pg_command() {
  local database="${1:-$POSTGRES_DB}"
  shift
  sudo -u "$POSTGRES_USER" psql -v ON_ERROR_STOP=1 -d "$database" -c "$*"
}

# Bytes of WAL the standby has received but not yet replayed, as seen by the
# primary. Returns 0 when no standby is attached.
replication_lag_bytes() {
  pg_scalar "$POSTGRES_DB" \
    "SELECT coalesce(max(pg_wal_lsn_diff(sent_lsn, replay_lsn))::bigint, 0) FROM pg_stat_replication;"
}
