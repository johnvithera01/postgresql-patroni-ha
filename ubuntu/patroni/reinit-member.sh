#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-patroni.sh
. "$SCRIPT_DIR/lib-patroni.sh"

require_root

member="${1:-$PATRONI_NAME}"
patronictl_wrap reinit "$PATRONI_SCOPE" "$member"
