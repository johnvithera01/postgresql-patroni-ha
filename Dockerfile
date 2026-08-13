FROM postgres:17-bookworm

USER root
RUN apt-get update \
  && apt-get install -y --no-install-recommends \
    python3 \
    python3-pip \
    python3-psycopg2 \
    python3-venv \
    curl \
    ca-certificates \
  && pip3 install --break-system-packages --no-cache-dir "patroni[etcd3]==4.1.0" \
  && rm -rf /var/lib/apt/lists/*

COPY lab/patroni/entrypoint.sh /usr/local/bin/patroni-entrypoint
RUN chmod 0755 /usr/local/bin/patroni-entrypoint

ENTRYPOINT ["patroni-entrypoint"]
CMD ["/etc/patroni.yml"]
