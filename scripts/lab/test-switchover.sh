#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

# Planned switchover: Patroni moves the leader role on demand and the HAProxy
# writer follows it without the application changing anything.

wait_for_leader
"$SCRIPT_DIR/setup-app.sh"

leader="$(leader_name)"
replica="$(replica_name)"
echo "leader=${leader} replica=${replica}"

wait_for_streaming
wait_for_sync_standby "$replica"

before="$(psql_via_haproxy 5000 "$APP_DB" -tAc "SELECT count(*) FROM public.ha_events;")"
marker="before-switchover-$(date +%s)"
psql_via_haproxy 5000 "$APP_DB" -c \
  "INSERT INTO public.ha_events (marker) VALUES ('${marker}');"
wait_for_replica_row "$replica" "$marker"
echo "row ${marker} is already on the synchronous standby"

echo "== Planned switchover to ${replica} =="
patronictl_on "$leader" switchover --candidate "$replica" --force
sleep 5
wait_for_leader

new_leader="$(leader_name)"
if [ "$new_leader" != "$replica" ]; then
  echo "Expected leader ${replica}, got ${new_leader}." >&2
  exit 1
fi

echo "== The old leader must rejoin as synchronous standby =="
wait_for_streaming 90
wait_for_sync_standby "$leader" 90

after_marker="after-switchover-$(date +%s)"
psql_via_haproxy 5000 "$APP_DB" -c \
  "INSERT INTO public.ha_events (marker) VALUES ('${after_marker}');"
wait_for_replica_row "$leader" "$after_marker"

expected=$((before + 2))
total="$(psql_via_haproxy 5000 "$APP_DB" -tAc "SELECT count(*) FROM public.ha_events;")"
if [ "$total" != "$expected" ]; then
  echo "Expected ${expected} rows after switchover, got ${total}." >&2
  exit 1
fi

wait_for_reader
reader_total="$(psql_via_haproxy 5001 "$APP_DB" -tAc "SELECT count(*) FROM public.ha_events;")"
echo "writer_rows=${total} reader_rows=${reader_total}"

echo "Switchover completed. No data lost and the writer port followed the new leader."
