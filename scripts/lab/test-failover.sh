#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

# Automatic failover: kill the leader container and prove that Patroni promotes
# the standby on its own, that the committed row survived, and that the HAProxy
# writer moves to the new primary.

wait_for_leader
"$SCRIPT_DIR/setup-app.sh"

leader="$(leader_name)"
replica="$(replica_name)"
wait_for_streaming
wait_for_sync_standby "$replica"

marker="before-kill-$(date +%s)"
psql_via_haproxy 5000 "$APP_DB" -c \
  "INSERT INTO public.ha_events (marker) VALUES ('${marker}');"
wait_for_replica_row "$replica" "$marker"
before="$(psql_via_haproxy 5000 "$APP_DB" -tAc "SELECT count(*) FROM public.ha_events;")"

echo "== Killing leader ${leader}; ${replica} must take over with no operator action =="
dc kill "$leader" >/dev/null
sleep 8
wait_for_leader 90

new_leader="$(leader_name)"
if [ "$new_leader" != "$replica" ]; then
  echo "Expected ${replica} to become leader, got ${new_leader:-unknown}." >&2
  exit 1
fi
echo "automatic promotion succeeded: leader=${new_leader}"

survived="$(psql_scalar "$new_leader" "$APP_DB" \
  "SELECT count(*) FROM public.ha_events WHERE marker = '${marker}';")"
if [ "$survived" != "1" ]; then
  echo "Committed row ${marker} was lost during failover." >&2
  exit 1
fi
echo "committed row ${marker} survived the promotion (RPO zero)"

# synchronous_mode_strict intentionally blocks commits while no synchronous
# standby exists. Bring the failed member back before testing a new commit.
echo "== Restarting ${leader} to restore RPO-zero writes =="
dc start "$leader" >/dev/null
wait_for_postgres_service "$leader" 90
wait_for_streaming 90
wait_for_sync_standby "$leader" 90

after_marker="after-kill-$(date +%s)"
psql_via_haproxy 5000 "$APP_DB" -c \
  "INSERT INTO public.ha_events (marker) VALUES ('${after_marker}');"
wait_for_replica_row "$leader" "$after_marker"

expected=$((before + 1))
total="$(psql_via_haproxy 5000 "$APP_DB" -tAc "SELECT count(*) FROM public.ha_events;")"
if [ "$total" != "$expected" ]; then
  echo "Expected ${expected} rows after failover, got ${total}." >&2
  exit 1
fi

echo "Automatic failover completed. The cluster writes again through HAProxy :5000."
