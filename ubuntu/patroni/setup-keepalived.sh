#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-patroni.sh
. "$SCRIPT_DIR/lib-patroni.sh"

require_root

: "${VIP_ADDRESS:?informe VIP_ADDRESS}"
: "${VIP_INTERFACE:?informe VIP_INTERFACE}"
: "${VRRP_ROUTER_ID:?informe VRRP_ROUTER_ID}"
: "${VRRP_PRIORITY:?informe VRRP_PRIORITY}"
: "${VRRP_PEER_IP:?informe VRRP_PEER_IP}"
validate_host "$VIP_ADDRESS" "VIP_ADDRESS"
validate_host "$VRRP_PEER_IP" "VRRP_PEER_IP"

echo "== Instalando Keepalived =="
apt-get update -y
apt-get install -y keepalived

cat > /etc/keepalived/keepalived.conf <<EOF
vrrp_script chk_haproxy {
    script "/usr/bin/systemctl is-active --quiet haproxy"
    interval 2
    fall 2
    rise 2
}

vrrp_instance VI_${VRRP_ROUTER_ID} {
    state BACKUP
    interface ${VIP_INTERFACE}
    virtual_router_id ${VRRP_ROUTER_ID}
    priority ${VRRP_PRIORITY}
    advert_int 1
    nopreempt
    unicast_src_ip ${PATRONI_NODE_IP}
    unicast_peer {
        ${VRRP_PEER_IP}
    }
    virtual_ipaddress {
        ${VIP_ADDRESS}/32 dev ${VIP_INTERFACE}
    }
    track_script {
        chk_haproxy
    }
}
EOF

keepalived --config-test --use-file=/etc/keepalived/keepalived.conf
systemctl enable --now keepalived
systemctl reload keepalived
systemctl is-active --quiet keepalived
echo "Keepalived pronto para VIP ${VIP_ADDRESS}."
