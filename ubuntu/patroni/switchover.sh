#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-patroni.sh
. "$SCRIPT_DIR/lib-patroni.sh"

require_root

candidate="${1:-}"
if [ -n "$candidate" ]; then
  patronictl_wrap switchover --candidate "$candidate"
else
  patronictl_wrap switchover
fi
