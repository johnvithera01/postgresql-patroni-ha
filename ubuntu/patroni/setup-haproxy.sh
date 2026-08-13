#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-patroni.sh
. "$SCRIPT_DIR/lib-patroni.sh"

require_root

: "${DB_NODE_1_NAME:=db1}"
: "${DB_NODE_1_IP:?informe DB_NODE_1_IP}"
: "${DB_NODE_2_NAME:=db2}"
: "${DB_NODE_2_IP:?informe DB_NODE_2_IP}"
: "${VIP_ADDRESS:?informe VIP_ADDRESS}"
validate_host "$DB_NODE_1_IP" "DB_NODE_1_IP"
validate_host "$DB_NODE_2_IP" "DB_NODE_2_IP"
validate_host "$VIP_ADDRESS" "VIP_ADDRESS"

echo "== Instalando HAProxy =="
apt-get update -y
apt-get install -y haproxy socat

cat > /etc/haproxy/haproxy.cfg <<EOF
global
    log /dev/log local0
    log /dev/log local1 notice
    chroot /var/lib/haproxy
    stats socket /run/haproxy/admin.sock mode 660 level admin
    stats timeout 30s
    user haproxy
    group haproxy
    daemon

defaults
    log global
    mode tcp
    option tcplog
    option clitcpka
    option srvtcpka
    timeout connect 5s
    timeout client 1m
    timeout server 1m
    timeout tunnel 30s

listen postgres_writer
    bind ${VIP_ADDRESS}:${HAPROXY_WRITE_PORT}
    option httpchk GET /primary
    http-check expect status 200
    default-server inter 2s fall 3 rise 2 on-marked-down shutdown-sessions
    server ${DB_NODE_1_NAME} ${DB_NODE_1_IP}:5432 check port ${PATRONI_RESTAPI_PORT}
    server ${DB_NODE_2_NAME} ${DB_NODE_2_IP}:5432 check port ${PATRONI_RESTAPI_PORT}

listen postgres_reader
    bind ${VIP_ADDRESS}:${HAPROXY_READ_PORT}
    option httpchk GET /replica
    http-check expect status 200
    default-server inter 2s fall 3 rise 2 on-marked-down shutdown-sessions
    server ${DB_NODE_1_NAME} ${DB_NODE_1_IP}:5432 check port ${PATRONI_RESTAPI_PORT}
    server ${DB_NODE_2_NAME} ${DB_NODE_2_IP}:5432 check port ${PATRONI_RESTAPI_PORT}
EOF

haproxy -c -f /etc/haproxy/haproxy.cfg
systemctl enable --now haproxy
systemctl reload haproxy
systemctl is-active --quiet haproxy
echo "HAProxy pronto em ${VIP_ADDRESS}:${HAPROXY_WRITE_PORT}."
