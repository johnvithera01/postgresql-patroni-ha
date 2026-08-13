#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

echo "== Patroni high availability: switchover + automatic failover =="
"$SCRIPT_DIR/reset-lab.sh"
"$SCRIPT_DIR/test-switchover.sh"
echo
"$SCRIPT_DIR/test-failover.sh"
echo
echo "All lab checks passed."
