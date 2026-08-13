# Production runbook (Ubuntu, Patroni only)

This path is Patroni-only. Do not run `pg_promote`, `pg_basebackup` rebuild scripts, or Debian `postgresql@` as the process manager.

## Inventory

Keep real IPs and passwords out of git.

| Node | Software |
| --- | --- |
| db1 | PostgreSQL 17, Patroni, etcd, HAProxy, Keepalived |
| db2 | PostgreSQL 17, Patroni, etcd, HAProxy, Keepalived |
| witness | etcd |

Place TLS material on the nodes before running scripts:

```text
/etc/pg-patroni-ha/tls/ca.crt
/etc/pg-patroni-ha/tls/etcd-client.crt
/etc/pg-patroni-ha/tls/etcd-client.key
/etc/pg-patroni-ha/tls/etcd-peer.crt
/etc/pg-patroni-ha/tls/etcd-peer.key
/etc/pg-patroni-ha/tls/postgresql.crt
/etc/pg-patroni-ha/tls/postgresql.key
```

The PostgreSQL certificate SAN list must include the VIP hostname and both DB hostnames.

## Install order

On db1, db2, and witness:

```bash
sudo ./ubuntu/install-env.sh ubuntu/env.example
sudo nano /etc/pg-patroni-ha/env
sudo bash ubuntu/patroni/setup-etcd.sh
```

On witness:

```bash
sudo bash ubuntu/patroni/setup-witness.sh
sudo bash ubuntu/monitor/install-cron.sh
```

On db1 and db2:

```bash
sudo bash ubuntu/patroni/setup-patroni-node.sh
```

Bootstrap db1, restore a validated backup onto the leader, then join db2:

```bash
# db1
sudo bash ubuntu/patroni/bootstrap-cluster.sh

# db2
sudo bash ubuntu/patroni/join-replica.sh
```

Apply the DCS tuning once, from the current leader only — it writes cluster-wide
configuration into etcd, so running it on both nodes is redundant:

```bash
sudo bash ubuntu/patroni/apply-dcs-tuning.sh
```

Then on db1 and db2:

```bash
sudo bash ubuntu/patroni/setup-haproxy.sh
sudo bash ubuntu/patroni/setup-keepalived.sh
sudo bash ubuntu/monitor/install-cron.sh
```

Point the application at `VIP:5000` for writes and `VIP:5001` for reads. Never at a node IP.

## Rehearse failover before going live

1. `sudo bash ubuntu/patroni/switchover.sh db2` — planned move, then confirm the app reconnects.
2. Power off the leader VM and confirm the standby is promoted with no operator action.
3. Boot the old leader and confirm it rejoins as synchronous standby (`status.sh`).

## Operations

```bash
sudo bash ubuntu/patroni/status.sh
sudo bash ubuntu/patroni/switchover.sh db2
sudo bash ubuntu/patroni/failover.sh db2
sudo bash ubuntu/patroni/reinit-member.sh db1
sudo bash ubuntu/monitor/check-all.sh
```

Use `switchover.sh` when the current leader is healthy and you are choosing the moment. Use `failover.sh` only when the leader is already gone and Patroni has not moved on its own.

## Monitoring

`install-cron.sh` runs `check-all.sh` every 5 minutes and logs to `/var/log/pg-patroni-ha/monitor.log`. It dispatches on `NODE_ROLE`: the `patroni` nodes run all three checks below, the `witness` runs only the etcd one. Run any of them by hand while debugging a single node:

| Check | Asserts |
| --- | --- |
| `ubuntu/monitor/check-etcd.sh` | endpoint health, endpoint status, and no active etcd alarms |
| `ubuntu/monitor/check-patroni-cluster.sh` | patroni service active, **exactly one** leader, a synchronous standby streaming, and replication lag under `MONITOR_MAX_LAG_BYTES` |
| `ubuntu/monitor/check-vip.sh` | haproxy and keepalived active, which node currently owns the VIP, and which HAProxy backends are UP |

Each exits non-zero on failure, so cron mail or any log scraper catches it. "Exactly one leader" is the check that matters most: two leaders means the quorum assumption broke.

If a rejoined member cannot catch up with `pg_rewind`, reinitialize it from the leader with `reinit-member.sh`. That clones the whole data directory, so plan for the disk and network cost.

## Limits

- RPO zero means writes stall without a synchronous standby.
- Losing witness plus one DB node loses quorum; the survivor stays read-only.
- Replication is not a backup. Use pgBackRest or equivalent for PITR.
- Keepalived/VRRP must be rehearsed on VMs, not in the Docker lab.
