#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

echo "Removing Patroni lab volumes."
dc down --volumes --remove-orphans
dc up -d --build
echo "Waiting for Patroni leader..."
wait_for_leader
wait_for_streaming
"$SCRIPT_DIR/status.sh"
