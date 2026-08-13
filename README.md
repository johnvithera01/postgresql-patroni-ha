# PostgreSQL 17 HA with Patroni

**English** | **[Português (pt-BR)](README.pt-BR.md)**

High-availability **PostgreSQL 17** cluster with **automatic failover**. Two database nodes, a witness for quorum, and a single stable address for the application.

This repository has **one HA model: Patroni**. There is no manual promote, no hand-built `pg_basebackup` rebuild path, and no dual-mode. Patroni elects the primary, promotes the standby, and rebuilds a broken member.

There is **one replication layer**: synchronous physical streaming between `db1` and `db2`, managed by Patroni. That is local HA with RPO zero.

```mermaid
flowchart TB
  App["Application<br/>read and write"]

  subgraph site["Patroni cluster"]
    direction TB
    VIP["Keepalived VIP<br/>stable address"]
    HAP["HAProxy"]
    VIP --> HAP

    subgraph routing["HAProxy ports"]
      W[":5000 writer<br/>primary only"]
      R[":5001 reader<br/>standby only"]
    end
    HAP --> W
    HAP --> R

    subgraph nodes["Database nodes"]
      DB1["db1<br/>PostgreSQL 17 + Patroni + etcd"]
      DB2["db2<br/>PostgreSQL 17 + Patroni + etcd"]
    end
    W -->|"GET /primary"| DB1
    W -.->|"if db2 is leader"| DB2
    R -.-> DB2
    R -.-> DB1
    DB1 <-->|"synchronous WAL<br/>synchronous_mode_strict"| DB2
  end

  subgraph quorum["etcd quorum — 2 of 3"]
    E1["etcd on db1"]
    E2["etcd on db2"]
    E3["witness<br/>etcd only, no PostgreSQL"]
    E1 --- E2
    E2 --- E3
    E3 --- E1
  end

  App --> VIP
  DB1 -.-> quorum
  DB2 -.-> quorum
```

The VIP and Keepalived exist **only in production** (VMs on the same L2 network). In the Docker lab the application talks to HAProxy directly.

---

## Contents

- [Problem this project solves](#problem-this-project-solves)
- [Component overview](#component-overview)
- [Replication](#replication)
- [What happens during failover](#what-happens-during-failover)
- [Docker lab](#docker-lab)
- [Ubuntu production](#ubuntu-production)
- [Day-to-day operations](#day-to-day-operations)
- [Limits and deliberate trade-offs](#limits-and-deliberate-trade-offs)
- [Repository layout](#repository-layout)
- [License](#license)

---

## Problem this project solves

The database must keep accepting writes if one machine dies, without waking anyone up.

If you only have two PostgreSQL servers with native replication and a manual promote:

- someone has to decide who the primary is;
- the application has to discover the new IP;
- a network split can leave you with two primaries and divergent data.

This project ties those pieces together:

| Need | How it is solved |
| --- | --- |
| Who is the primary? | Patroni + etcd. Only one node holds the leader lock. |
| How does the app find the writer? | Keepalived (VIP) + HAProxy on port `5000`, health-checking `GET /primary`. |
| Who promotes the standby at 3am? | Patroni does, on its own, as soon as the leader lock expires. |
| What if the two database nodes disagree? | A third vote: the **witness**, which runs etcd only. |
| Can the last committed transaction be lost? | No. `synchronous_mode_strict` confirms `COMMIT` only after the synchronous standby has the WAL. |

---

## Component overview

```mermaid
flowchart LR
  subgraph dbpair["Database pair"]
    P["Patroni"]
    PG["PostgreSQL 17"]
    P --> PG
  end

  subgraph dcs["DCS"]
    ET["etcd 3.5"]
  end

  subgraph edge["Entry"]
    KA["Keepalived"]
    HA["HAProxy"]
    KA --> HA
  end

  P <-->|"cluster state<br/>leader lock"| ET
  HA -->|"HTTP :8008<br/>/primary or /replica"| P
  HA -->|"TCP :5432"| PG
```

| Piece | Where it runs | Role |
| --- | --- | --- |
| **PostgreSQL 17** | `db1`, `db2` | Database, `wal_level=replica`. |
| **Patroni 4.1** | `db1`, `db2` | Postgres supervisor: bootstrap, replica, promote, rewind/reinit. |
| **etcd** | `db1`, `db2`, `witness` | Stores cluster config and the leader lock. Quorum = 2 of 3. |
| **witness** | its own machine | Third vote. **No** PostgreSQL. Without it, two database nodes can tie. |
| **HAProxy** | `db1` and `db2` (production) | Sends writes only to whoever returns `200` on `/primary`. |
| **Keepalived** | `db1` and `db2` (production) | Advertises a VIP. The application does not need each VM's IP. |
| **watchdog** | `db1`, `db2` (production) | Reboots a node that loses the lock and cannot demote in time. |

---

## Replication

```mermaid
flowchart LR
  L["Primary"] -->|"physical slot db2<br/>synchronous_commit"| S["Synchronous standby"]
```

- `db1` and `db2` form a single Patroni scope (`pg-ha`).
- The leader accepts writes. The standby applies WAL through a physical slot named after the member (`db1` / `db2`).
- `synchronous_mode: true` and `synchronous_mode_strict: true`: `COMMIT` waits for the synchronous standby.
- If that standby is down, **new writes stall**. That is the RPO-zero trade-off, not a bug.
- The standby serves read-only queries on HAProxy `:5001` (`hot_standby=on`).
- Ubuntu watchdog: if Patroni loses the lock and cannot demote Postgres in time, the node reboots.

---

## What happens during failover

### Planned switchover (`patronictl switchover`)

Used for a maintenance window. Patroni only switches if the candidate is already `sync_standby` in the DCS.

```mermaid
sequenceDiagram
  autonumber
  participant Ops as Operator
  participant Pat as Patroni
  participant Old as Current primary
  participant New as Sync standby
  participant Hap as HAProxy
  participant App as Application

  Ops->>Pat: switchover --candidate dbX
  Pat->>New: promote
  Pat->>Old: demote to replica
  Hap->>Pat: GET /primary
  Hap-->>Hap: :5000 points at the new leader
  App->>Hap: reconnects, same address
```

### Abrupt failover (crash / `kill` of the leader)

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
  Etcd-->>Live: leader lock expired
  Live->>Live: promote PostgreSQL
  Hap->>Live: GET /primary = 200
  Note over Hap: on-marked-down shutdown-sessions<br/>closes connections stuck on the dead node
  Note over App: synchronous_mode_strict:<br/>COMMIT returns only after the dead<br/>node rejoins as sync standby
```

No operator action is required for the promotion itself. After a crash, the old node may come back with `pg_rewind`. If rewind is not possible, use `patronictl reinit` to clone that member from the current leader.

---

## Docker lab

Compose starts the **whole cluster on one machine**. It is for learning and CI. It is **not** production: there is no Keepalived/VIP, and every node shares the same host.

Requirements: Docker Compose v2, Bash, and `python3` on the host — the scripts parse Patroni's `/cluster` JSON locally to decide when a member really is the synchronous standby.

```bash
./scripts/lab/reset-lab.sh
./scripts/lab/status.sh
./scripts/lab/setup-app.sh
./scripts/lab/test-switchover.sh
./scripts/lab/test-failover.sh
```

The full test (reset + switchover + kill the leader) is:

```bash
./scripts/lab/test-ha.sh
```

`test-failover.sh` kills the leader container, then asserts that Patroni promoted the standby on its own, that the committed row survived, and that HAProxy `:5000` accepts writes again.

### What starts

| Service | Role | Host port |
| --- | --- | --- |
| `etcd1`, `etcd2`, `etcd3` | Quorum. `etcd3` is the witness | internal |
| `db1`, `db2` | Patroni + PostgreSQL 17 | internal |
| `haproxy` | writer / reader | `127.0.0.1:15000` and `:15001` |

```mermaid
flowchart LR
  subgraph host["Your machine"]
    C1["psql :15000<br/>writer"]
    C2["psql :15001<br/>reader"]
  end

  subgraph compose["docker compose"]
    H["haproxy"]
    D1["db1"]
    D2["db2"]
    E["etcd × 3"]
  end

  C1 --> H
  C2 --> H
  H --> D1
  H --> D2
  D1 --- E
  D2 --- E
```

Example connections:

```bash
psql "host=127.0.0.1 port=15000 user=postgres dbname=appdb"   # writer
psql "host=127.0.0.1 port=15001 user=postgres dbname=appdb"   # reader
```

If those host ports are already taken, copy `.env.example` to `.env` and change `WRITE_PORT` / `READ_PORT`. Compose reads it automatically; nothing else needs editing.

Lab passwords live in `scripts/lab/lib.sh` (`postgres_pass`). They are demo values. Do not use them in production.

---

## Ubuntu production

Three machines. Full runbook: [docs/production.md](docs/production.md). Architecture: [docs/architecture.md](docs/architecture.md).

```mermaid
flowchart TB
  subgraph vm1["VM db1"]
    P1[Patroni + PG 17]
    ET1[etcd]
    HA1[HAProxy]
    KA1[Keepalived]
  end

  subgraph vm2["VM db2"]
    P2[Patroni + PG 17]
    ET2[etcd]
    HA2[HAProxy]
    KA2[Keepalived]
  end

  subgraph vm3["VM witness"]
    ET3[etcd]
  end

  VIP["VIP 10.0.10.20"]
  KA1 --- VIP
  KA2 --- VIP
  VIP --> HA1
  VIP --> HA2
  ET1 --- ET2 --- ET3
  P1 <-->|"sync streaming"| P2
```

| Node | Software |
| --- | --- |
| `db1` | PostgreSQL 17, Patroni, etcd, HAProxy, Keepalived |
| `db2` | the same |
| `witness` | etcd only |

Decisions already baked into the scripts:

- PostgreSQL 17 and Patroni 4.1+
- `synchronous_mode_strict` (RPO zero)
- TLS for etcd and PostgreSQL
- watchdog required
- clean install plus restore; **not** an in-place conversion of an existing Debian cluster

Short order (detail in [docs/production.md](docs/production.md)):

```bash
# on db1, db2, and witness
sudo ./ubuntu/install-env.sh ubuntu/env.example
sudo nano /etc/pg-patroni-ha/env
sudo bash ubuntu/patroni/setup-etcd.sh

# witness
sudo bash ubuntu/patroni/setup-witness.sh

# db1 and db2
sudo bash ubuntu/patroni/setup-patroni-node.sh
sudo bash ubuntu/patroni/bootstrap-cluster.sh   # first node only
sudo bash ubuntu/patroni/join-replica.sh        # second node
sudo bash ubuntu/patroni/apply-dcs-tuning.sh    # current leader only
sudo bash ubuntu/patroni/setup-haproxy.sh
sudo bash ubuntu/patroni/setup-keepalived.sh
sudo bash ubuntu/monitor/install-cron.sh
```

Place certificates in `/etc/pg-patroni-ha/tls/` **before** running the scripts. The PostgreSQL certificate SAN list must include the VIP hostname and both database hostnames.

---

## Day-to-day operations

```bash
sudo bash ubuntu/patroni/status.sh
sudo bash ubuntu/patroni/switchover.sh db2
sudo bash ubuntu/patroni/failover.sh db2
sudo bash ubuntu/patroni/reinit-member.sh db1
sudo bash ubuntu/monitor/check-all.sh
```

Use `switchover.sh` when the current leader is healthy and you are choosing the moment. Use `failover.sh` only when the leader is already gone and Patroni has not moved on its own.

`check-all.sh` runs on cron every 5 minutes and dispatches by `NODE_ROLE`. The individual checks — `check-etcd.sh`, `check-patroni-cluster.sh`, `check-vip.sh` — can be run by hand against one node; see [docs/production.md](docs/production.md#monitoring) for what each asserts.

---

## Limits and deliberate trade-offs

- **RPO zero stalls writes** when there is no synchronous standby. If the priority is "keep writing even alone", this design is the wrong one.
- Losing the witness **and** one database node at the same time loses quorum. The survivor has no lock and will not become primary. That is intentional.
- Replication is **not** a backup. Use pgBackRest (or equivalent) for PITR.
- Keepalived/VRRP needs a real L2 network. The Docker lab does not test the VIP.
- HAProxy terminates TCP: PostgreSQL sees the proxy IP, not the client. Restrict the application CIDR on the firewall/HAProxy as well as in `pg_hba`.
- This is local HA on one L2 network. It does not survive losing the whole site.
- This repository does not migrate an existing production Postgres. It bootstraps a new cluster, restores a validated backup on the leader, then joins the standby.

---

## Repository layout

```text
README.md                  English documentation
README.pt-BR.md            Portuguese documentation
Dockerfile                 Patroni + PostgreSQL 17 lab image
docker-compose.yml         Lab
lab/patroni/               Lab Patroni config + entrypoint
lab/haproxy/               Lab HAProxy
scripts/lab/               Reset, status, app setup, HA tests
ubuntu/patroni/            etcd, Patroni, HAProxy, Keepalived, switchover
ubuntu/monitor/            Cron checks
docs/architecture.md       Replication, quorum, what Patroni does not do
docs/production.md         Ubuntu runbook
```

CI (`.github/workflows/ci.yml`) validates Bash/ShellCheck/Compose and runs `test-ha.sh`.

---

## License

MIT. See [LICENSE](LICENSE).
