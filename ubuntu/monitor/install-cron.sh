#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

require_root
: "${NODE_ROLE:?set NODE_ROLE in /etc/pg-patroni-ha/env}"

INSTALL_DIR="${INSTALL_DIR:-/opt/pg-patroni-ha}"
ENV_DIR="/etc/pg-patroni-ha"
LOG_DIR="/var/log/pg-patroni-ha"
CRON_FILE="/etc/cron.d/pg-patroni-ha"
LOGROTATE_FILE="/etc/logrotate.d/pg-patroni-ha"

case "$INSTALL_DIR" in
  /opt/*) ;;
  *)
    echo "INSTALL_DIR must be an absolute path under /opt: ${INSTALL_DIR}" >&2
    exit 1
    ;;
esac

if [ ! -f "$ENV_DIR/env" ]; then
  echo "${ENV_DIR}/env is missing. Run install-env.sh first." >&2
  exit 1
fi

stage_dir="$(mktemp -d)"
trap 'rm -rf "$stage_dir"' EXIT
mkdir -p "${stage_dir}/ubuntu"
cp -a "${SCRIPT_DIR}/." "${stage_dir}/ubuntu/"

echo "== Installing scripts in ${INSTALL_DIR} =="
install -d -m 0755 "$INSTALL_DIR"
install -d -m 0750 "$ENV_DIR"
install -d -m 0755 "$LOG_DIR"

rm -rf "${INSTALL_DIR}/ubuntu"
cp -a "${stage_dir}/ubuntu" "${INSTALL_DIR}/"
find "${INSTALL_DIR}/ubuntu" -name '*.sh' -exec chmod +x {} +

cat > "$CRON_FILE" <<EOF
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

*/5 * * * * root set -a && . ${ENV_DIR}/env && set +a && ${INSTALL_DIR}/ubuntu/monitor/check-all.sh >> ${LOG_DIR}/monitor.log 2>&1
EOF
chmod 0644 "$CRON_FILE"

cat > "$LOGROTATE_FILE" <<EOF
${LOG_DIR}/monitor.log {
    weekly
    rotate 8
    compress
    missingok
    notifempty
    copytruncate
}
EOF
chmod 0644 "$LOGROTATE_FILE"

echo "Monitoring installed."
echo "  env=${ENV_DIR}/env"
echo "  logs=${LOG_DIR}/monitor.log"
echo "  cron=${CRON_FILE}"
