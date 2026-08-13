#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../patroni/lib-patroni.sh
. "$SCRIPT_DIR/patroni/lib-patroni.sh"

failures=0
ok() { echo "OK: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

: "${VIP_ADDRESS:?set VIP_ADDRESS}"

echo "== VIP / HAProxy =="
echo "checked_at=$(date -Is)"
echo "hostname=$(hostname -s)"

if systemctl is-active --quiet haproxy; then
  ok "haproxy active"
else
  fail "haproxy inactive"
fi

if systemctl is-active --quiet keepalived; then
  ok "keepalived active"
else
  fail "keepalived inactive"
fi

if ip address show | grep -Fq "$VIP_ADDRESS"; then
  echo "vip_owner=local"
else
  echo "vip_owner=remote_or_missing"
fi

if command -v socat >/dev/null 2>&1 && [ -S /run/haproxy/admin.sock ]; then
  printf 'show stat\n' | socat - /run/haproxy/admin.sock | awk -F, '$1 ~ /^postgres_/ && $18 == "UP" {print "haproxy_up_backend=" $1 "/" $2}'
fi

if [ "$failures" -gt 0 ]; then
  exit 1
fi
