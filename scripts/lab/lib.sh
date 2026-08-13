#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

: "${POSTGRES_USER:=postgres}"
: "${POSTGRES_PASSWORD:=postgres_pass}"
: "${POSTGRES_DB:=postgres}"
: "${APP_DB:=appdb}"

dc() {
  (cd "$PROJECT_DIR" && docker compose "$@")
}

psql_on() {
  local service="$1"
  local database="$2"
  shift 2
  dc exec -T -e PGPASSWORD="$POSTGRES_PASSWORD" "$service" psql \
    -v ON_ERROR_STOP=1 \
    -U "$POSTGRES_USER" \
    -d "$database" \
    "$@"
}

psql_scalar() {
  local service="$1"
  local database="$2"
  local sql="$3"
  psql_on "$service" "$database" -tAc "$sql"
}

# Runs psql from inside db1/db2 against an HAProxy port (5000 writer, 5001 reader),
# which is how an application reaches the cluster.
psql_via_haproxy() {
  local port="$1"
  local database="$2"
  shift 2
  local service
  service="$(alive_db)"
  dc exec -T -e PGPASSWORD="$POSTGRES_PASSWORD" "$service" psql \
    -v ON_ERROR_STOP=1 \
    -h haproxy -p "$port" \
    -U "$POSTGRES_USER" \
    -d "$database" \
    "$@"
}

wait_for_postgres_service() {
  local service="$1"
  local attempts="${2:-60}"
  for _ in $(seq 1 "$attempts"); do
    if dc exec -T "$service" pg_isready -U "$POSTGRES_USER" </dev/null >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  echo "PostgreSQL in ${service} did not become ready." >&2
  return 1
}

# The probes below always read from /dev/null: `docker compose exec -T` inherits
# stdin, and a probe called inside a command substitution would otherwise eat the
# heredoc that the caller is feeding to psql.
alive_db() {
  local service
  for service in db1 db2; do
    if dc exec -T "$service" true </dev/null >/dev/null 2>&1; then
      echo "$service"
      return 0
    fi
  done
  return 1
}

fetch_cluster_json() {
  local service
  for service in db1 db2; do
    if dc exec -T "$service" curl -sf "http://127.0.0.1:8008/cluster" </dev/null 2>/dev/null; then
      return 0
    fi
  done
  return 1
}

wait_for_leader() {
  local attempts="${1:-60}"
  local service
  for _ in $(seq 1 "$attempts"); do
    service="$(alive_db 2>/dev/null || true)"
    if [ -n "$service" ] && dc exec -T "$service" pg_isready -h haproxy -p 5000 -U "$POSTGRES_USER" </dev/null >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  echo "Patroni writer did not become ready on HAProxy :5000." >&2
  return 1
}

wait_for_reader() {
  local attempts="${1:-60}"
  local service
  for _ in $(seq 1 "$attempts"); do
    service="$(alive_db 2>/dev/null || true)"
    if [ -n "$service" ] && dc exec -T "$service" pg_isready -h haproxy -p 5001 -U "$POSTGRES_USER" </dev/null >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  echo "Patroni reader did not become ready on HAProxy :5001." >&2
  return 1
}

wait_for_streaming() {
  local attempts="${1:-60}"
  local leader
  local count
  for _ in $(seq 1 "$attempts"); do
    leader="$(leader_name 2>/dev/null || true)"
    if [ -n "$leader" ]; then
      count="$(psql_scalar "$leader" postgres "SELECT count(*) FROM pg_stat_replication WHERE state = 'streaming';" 2>/dev/null || true)"
      if [ "${count:-0}" -ge 1 ]; then
        return 0
      fi
    fi
    sleep 2
  done
  echo "No streaming replica attached to the Patroni leader." >&2
  return 1
}

wait_for_sync_standby() {
  local candidate="$1"
  local attempts="${2:-60}"
  local cluster_json
  local ready
  for _ in $(seq 1 "$attempts"); do
    cluster_json="$(fetch_cluster_json 2>/dev/null || true)"
    if [ -n "$cluster_json" ]; then
      ready="$(python3 - "$candidate" "$cluster_json" <<'PY'
import json
import sys

candidate = sys.argv[1]
cluster = json.loads(sys.argv[2])
print(any(
    member.get("name") == candidate
    and member.get("role") == "sync_standby"
    and member.get("state") == "streaming"
    for member in cluster.get("members", [])
))
PY
)"
      if [ "$ready" = "True" ]; then
        return 0
      fi
    fi
    sleep 1
  done
  echo "${candidate} did not become Patroni's synchronous standby." >&2
  return 1
}

# Waits until the replica has replayed a given row, proving the write survived
# on the standby and not only on the primary.
wait_for_replica_row() {
  local service="$1"
  local marker="$2"
  local attempts="${3:-60}"
  local found
  for _ in $(seq 1 "$attempts"); do
    found="$(psql_scalar "$service" "$APP_DB" \
      "SELECT count(*) FROM public.ha_events WHERE marker = '$(sql_escape_literal "$marker")';" 2>/dev/null || true)"
    if [ "${found:-0}" -ge 1 ]; then
      return 0
    fi
    sleep 1
  done
  echo "Replica ${service} did not replay marker ${marker}." >&2
  return 1
}

leader_name() {
  if dc exec -T db1 curl -sf "http://127.0.0.1:8008/primary" </dev/null >/dev/null 2>&1; then
    echo db1
    return 0
  fi
  if dc exec -T db2 curl -sf "http://127.0.0.1:8008/primary" </dev/null >/dev/null 2>&1; then
    echo db2
    return 0
  fi
  echo "No Patroni leader found." >&2
  return 1
}

replica_name() {
  local leader
  leader="$(leader_name)"
  if [ "$leader" = "db1" ]; then
    echo db2
  else
    echo db1
  fi
}

patronictl_on() {
  local service="$1"
  shift
  dc exec -T "$service" patronictl -c /etc/patroni.yml "$@"
}

sql_escape_literal() {
  printf '%s' "$1" | sed "s/'/''/g"
}
