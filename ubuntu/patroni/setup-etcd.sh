#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-patroni.sh
. "$SCRIPT_DIR/lib-patroni.sh"

require_root

: "${ETCD_NAME:=${PATRONI_NAME}}"
: "${ETCD_NODE_IP:=${PATRONI_NODE_IP}}"
: "${ETCD_INITIAL_CLUSTER:?informe ETCD_INITIAL_CLUSTER}"
: "${ETCD_CA_CERT:?informe ETCD_CA_CERT}"
: "${ETCD_PEER_CERT:?informe ETCD_PEER_CERT}"
: "${ETCD_PEER_KEY:?informe ETCD_PEER_KEY}"
: "${ETCD_CLIENT_CERT:?informe ETCD_CLIENT_CERT}"
: "${ETCD_CLIENT_KEY:?informe ETCD_CLIENT_KEY}"

require_file "$ETCD_CA_CERT"
require_file "$ETCD_PEER_CERT"
require_file "$ETCD_PEER_KEY"
require_file "$ETCD_CLIENT_CERT"
require_file "$ETCD_CLIENT_KEY"
validate_host "$ETCD_NODE_IP" "ETCD_NODE_IP"

echo "== Instalando etcd =="
apt-get update -y
apt-get install -y etcd-server etcd-client

install -d -o etcd -g etcd -m 0750 /var/lib/etcd
install -d -m 0755 /etc/etcd

cat > /etc/etcd/etcd.conf.yml <<EOF
name: ${ETCD_NAME}
data-dir: /var/lib/etcd
initial-advertise-peer-urls: https://${ETCD_NODE_IP}:2380
listen-peer-urls: https://${ETCD_NODE_IP}:2380
advertise-client-urls: https://${ETCD_NODE_IP}:2379
listen-client-urls: https://${ETCD_NODE_IP}:2379,https://127.0.0.1:2379
initial-cluster: ${ETCD_INITIAL_CLUSTER}
initial-cluster-state: new
client-transport-security:
  cert-file: ${ETCD_CLIENT_CERT}
  key-file: ${ETCD_CLIENT_KEY}
  client-cert-auth: true
  trusted-ca-file: ${ETCD_CA_CERT}
peer-transport-security:
  cert-file: ${ETCD_PEER_CERT}
  key-file: ${ETCD_PEER_KEY}
  client-cert-auth: true
  trusted-ca-file: ${ETCD_CA_CERT}
EOF
chmod 0640 /etc/etcd/etcd.conf.yml
chown root:etcd /etc/etcd/etcd.conf.yml

systemctl enable --now etcd
systemctl is-active --quiet etcd

echo "== Verificando quorum etcd =="
etcdctl_wrap endpoint health
etcdctl_wrap endpoint status --write-out=table
