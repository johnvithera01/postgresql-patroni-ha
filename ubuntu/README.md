# Ubuntu scripts

Patroni-only production scripts. Copy `env.example` to `/etc/pg-patroni-ha/env` with `install-env.sh`.

Roles:

- `NODE_ROLE=patroni` on db1 and db2
- `NODE_ROLE=witness` on the etcd-only node

See [docs/production.md](../docs/production.md).
