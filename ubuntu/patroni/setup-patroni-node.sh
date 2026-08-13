#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-patroni.sh
. "$SCRIPT_DIR/lib-patroni.sh"

require_root

: "${PATRONI_NODE_IP:?informe PATRONI_NODE_IP}"
: "${ETCD_ENDPOINTS:?informe ETCD_ENDPOINTS}"
: "${PATRONI_ETCD_HOSTS:=$ETCD_ENDPOINTS}"
: "${PATRONI_SUPERUSER_PASSWORD:?informe PATRONI_SUPERUSER_PASSWORD}"
: "${PATRONI_REPLICATION_PASSWORD:?informe PATRONI_REPLICATION_PASSWORD}"
: "${PATRONI_REWIND_PASSWORD:?informe PATRONI_REWIND_PASSWORD}"
: "${PATRONI_RESTAPI_USER:?informe PATRONI_RESTAPI_USER}"
: "${PATRONI_RESTAPI_PASSWORD:?informe PATRONI_RESTAPI_PASSWORD}"
: "${PG_SSL_CERT_FILE:?informe PG_SSL_CERT_FILE}"
: "${PG_SSL_KEY_FILE:?informe PG_SSL_KEY_FILE}"
: "${PG_SSL_CA_FILE:?informe PG_SSL_CA_FILE}"

require_patroni_tls
require_file "$PG_SSL_CERT_FILE"
require_file "$PG_SSL_KEY_FILE"
require_file "$PG_SSL_CA_FILE"
validate_host "$PATRONI_NODE_IP" "PATRONI_NODE_IP"
validate_cidr "${APP_ACCESS_CIDR:?informe APP_ACCESS_CIDR}" "APP_ACCESS_CIDR"

echo "== Instalando PostgreSQL ${PG_VERSION}, Patroni, watchdog e dependencias =="
apt-get update -y
apt-get install -y \
  "postgresql-${PG_VERSION}" \
  "postgresql-client-${PG_VERSION}" \
  python3-venv python3-pip python3-psycopg2 \
  curl jq watchdog

install -d -m 0755 /opt/pg-patroni-ha
python3 -m venv /opt/pg-patroni-ha/patroni-venv
/opt/pg-patroni-ha/patroni-venv/bin/pip install --upgrade pip
/opt/pg-patroni-ha/patroni-venv/bin/pip install "patroni[etcd3]>=${PATRONI_VERSION_MIN}"
require_patroni_version

echo "== Transferindo ciclo de vida do PostgreSQL para o Patroni =="
systemctl disable --now "$(pg_service)" || true
if [ -f "/etc/postgresql/${PG_VERSION}/${PG_CLUSTER}/start.conf" ]; then
  printf 'manual\n' > "/etc/postgresql/${PG_VERSION}/${PG_CLUSTER}/start.conf"
fi

install -d -m 0750 /etc/patroni
install -d -o postgres -g postgres -m 0700 "$PGDATA"

cat > "$PATRONI_CONFIG" <<EOF
scope: ${PATRONI_SCOPE}
namespace: ${PATRONI_NAMESPACE}
name: ${PATRONI_NAME}

restapi:
  listen: ${PATRONI_NODE_IP}:${PATRONI_RESTAPI_PORT}
  connect_address: ${PATRONI_NODE_IP}:${PATRONI_RESTAPI_PORT}
  authentication:
    username: ${PATRONI_RESTAPI_USER}
    password: ${PATRONI_RESTAPI_PASSWORD}

etcd3:
  hosts: ${PATRONI_ETCD_HOSTS}
  protocol: ${PATRONI_ETCD_PROTOCOL}
  cacert: ${ETCD_CA_CERT}
  cert: ${ETCD_CLIENT_CERT}
  key: ${ETCD_CLIENT_KEY}

bootstrap:
  dcs:
    ttl: 30
    loop_wait: 10
    retry_timeout: 10
    maximum_lag_on_failover: 1048576
    synchronous_mode: true
    synchronous_mode_strict: true
    postgresql:
      use_pg_rewind: true
      use_slots: true
      parameters:
        wal_level: replica
        hot_standby: "on"
        hot_standby_feedback: "on"
        max_wal_senders: 20
        max_replication_slots: 20
        wal_keep_size: 512MB
        ssl: "on"
        ssl_cert_file: ${PG_SSL_CERT_FILE}
        ssl_key_file: ${PG_SSL_KEY_FILE}
        ssl_ca_file: ${PG_SSL_CA_FILE}
  initdb:
    - encoding: UTF8
    - data-checksums
  pg_hba:
    - hostssl replication replicator 127.0.0.1/32 scram-sha-256
    - hostssl replication replicator ${APP_ACCESS_CIDR} scram-sha-256
    - hostssl all all ${APP_ACCESS_CIDR} scram-sha-256
  users:
    admin:
      password: ${PATRONI_SUPERUSER_PASSWORD}
      options:
        - createrole
        - createdb

postgresql:
  listen: ${PATRONI_NODE_IP}:5432
  connect_address: ${PATRONI_NODE_IP}:5432
  data_dir: ${PGDATA}
  bin_dir: /usr/lib/postgresql/${PG_VERSION}/bin
  authentication:
    superuser:
      username: postgres
      password: ${PATRONI_SUPERUSER_PASSWORD}
    replication:
      username: replicator
      password: ${PATRONI_REPLICATION_PASSWORD}
    rewind:
      username: rewind
      password: ${PATRONI_REWIND_PASSWORD}
  parameters:
    unix_socket_directories: /var/run/postgresql

watchdog:
  mode: ${WATCHDOG_MODE}
  device: /dev/watchdog

tags:
  nofailover: false
  noloadbalance: false
  clonefrom: false
  nosync: false
EOF

chmod 0600 "$PATRONI_CONFIG"
chown postgres:postgres "$PATRONI_CONFIG"

cat > /etc/systemd/system/patroni.service <<EOF
[Unit]
Description=Patroni PostgreSQL HA
After=network-online.target etcd.service
Wants=network-online.target

[Service]
Type=simple
User=postgres
Group=postgres
EnvironmentFile=/etc/pg-patroni-ha/env
ExecStart=${PATRONI_BIN} ${PATRONI_CONFIG}
KillMode=process
TimeoutSec=30
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable patroni

echo "Patroni configurado. Use bootstrap-cluster.sh no primeiro no ou join-replica.sh no segundo."
