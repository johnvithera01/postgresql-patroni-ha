# Architecture

Patroni owns the whole cluster: it elects the primary, promotes the standby, and rebuilds a broken member. There is one replication layer — synchronous physical streaming between two PostgreSQL 17 nodes.

```mermaid
flowchart TB
  App["Application<br/>read and write"]

  subgraph site["Patroni cluster"]
    VIP["Keepalived VIP"]
    HAP["HAProxy :5000 writer / :5001 reader"]
    VIP --> HAP
    DB1["db1 — PostgreSQL 17 + Patroni"]
    DB2["db2 — PostgreSQL 17 + Patroni"]
    HAP -->|"GET /primary"| DB1
    HAP -.->|"GET /replica"| DB2
    DB1 <-->|"synchronous physical WAL"| DB2
  end

  subgraph quorum["etcd quorum, majority 2 of 3"]
    E1["etcd on db1"]
    E2["etcd on db2"]
    E3["witness etcd only"]
    E1 --- E2 --- E3 --- E1
  end

  App --> VIP
  DB1 -.-> quorum
  DB2 -.-> quorum
```

Keepalived is production-only. The Docker lab exposes HAProxy on localhost instead of a VIP.

## Physical streaming, Patroni-managed

- `db1` and `db2` are one Patroni scope (`pg-ha`).
- The leader takes writes. Only the node holding the etcd leader lock can be the leader.
- The replica streams WAL through a physical slot named after the Patroni member.
- `synchronous_mode: true` and `synchronous_mode_strict: true`: `COMMIT` returns only after the synchronous standby has the WAL. That is RPO zero.
- If the standby is down, new writes stall. That is the deliberate trade-off, not a bug.
- `wal_level` is `replica`. This cluster does not publish logical replication.

## Automatic failover

```mermaid
sequenceDiagram
  autonumber
  participant App as Application
  participant Hap as HAProxy
  participant Dead as Dead leader
  participant Live as Standby
  participant Etcd as etcd

  App->>Hap: COMMIT
  Dead--xHap: health check fails
  Etcd-->>Live: leader lock expired (ttl 30s)
  Live->>Live: promote PostgreSQL
  Hap->>Live: GET /primary returns 200
  Note over Hap: on-marked-down shutdown-sessions<br/>closes sessions stuck on the dead node
  App->>Hap: reconnects to :5000 and writes again
```

No operator action is required. The application keeps using the same address; only the HAProxy backend changes.

After a crash, the old node rejoins with `pg_rewind` when possible. If rewind is not possible, reinitialize that member from the current leader with `reinit-member.sh`.

## Quorum and the witness

Two database nodes cannot vote safely.

- With 2 etcd members, a network split can produce two leaders.
- The witness is a third etcd member with no PostgreSQL.
- Majority is 2 of 3.
- Losing the witness and one DB node leaves the survivor read-only. That is intentional.

## Routing

- Keepalived publishes one VIP, so the application never needs a node IP.
- HAProxy on that VIP checks Patroni `GET /primary` for the writer port and `GET /replica` for the reader port.
- `on-marked-down shutdown-sessions` closes stuck TCP sessions so clients reconnect instead of hanging on a dead backend.
- PostgreSQL sees the HAProxy address, not the original client IP. Restrict the application CIDR on HAProxy/firewall as well as `pg_hba`.

## What Patroni does not do

- It does not replace backups or PITR. Use pgBackRest or equivalent.
- It does not replicate to a remote or reporting server. This repository is local HA only.
- It does not protect against a full site loss. Two nodes plus a witness live on the same L2 network.
