# PostgreSQL 17 HA com Patroni

**[English](README.md)** | **Português (pt-BR)**

Cluster **PostgreSQL 17** de alta disponibilidade com **failover automático**. Dois nós de banco, uma testemunha para o quórum e um único endereço estável para a aplicação.

Este repositório tem **um único modelo de HA: Patroni**. Não há promote manual, não há caminho de reconstrução artesanal com `pg_basebackup` e não há modo duplo. O Patroni elege o primário, promove o standby e reconstrói um membro quebrado.

Existe **uma única camada de replicação**: streaming físico síncrono entre `db1` e `db2`, gerenciado pelo Patroni. É HA local com RPO zero.

```mermaid
flowchart TB
  App["Aplicação<br/>leitura e escrita"]

  subgraph site["Cluster Patroni"]
    direction TB
    VIP["VIP do Keepalived<br/>endereço estável"]
    HAP["HAProxy"]
    VIP --> HAP

    subgraph routing["Portas do HAProxy"]
      W[":5000 escrita<br/>só o primário"]
      R[":5001 leitura<br/>só o standby"]
    end
    HAP --> W
    HAP --> R

    subgraph nodes["Nós de banco"]
      DB1["db1<br/>PostgreSQL 17 + Patroni + etcd"]
      DB2["db2<br/>PostgreSQL 17 + Patroni + etcd"]
    end
    W -->|"GET /primary"| DB1
    W -.->|"se o db2 for líder"| DB2
    R -.-> DB2
    R -.-> DB1
    DB1 <-->|"WAL síncrono<br/>synchronous_mode_strict"| DB2
  end

  subgraph quorum["Quórum etcd — 2 de 3"]
    E1["etcd no db1"]
    E2["etcd no db2"]
    E3["witness<br/>só etcd, sem PostgreSQL"]
    E1 --- E2
    E2 --- E3
    E3 --- E1
  end

  App --> VIP
  DB1 -.-> quorum
  DB2 -.-> quorum
```

O VIP e o Keepalived existem **apenas em produção** (VMs na mesma rede L2). No laboratório Docker a aplicação fala direto com o HAProxy.

---

## Conteúdo

- [Problema que este projeto resolve](#problema-que-este-projeto-resolve)
- [Visão dos componentes](#visão-dos-componentes)
- [Replicação](#replicação)
- [O que acontece durante o failover](#o-que-acontece-durante-o-failover)
- [Laboratório Docker](#laboratório-docker)
- [Produção Ubuntu](#produção-ubuntu)
- [Operação do dia a dia](#operação-do-dia-a-dia)
- [Limites e trade-offs deliberados](#limites-e-trade-offs-deliberados)
- [Estrutura do repositório](#estrutura-do-repositório)
- [Licença](#licença)

---

## Problema que este projeto resolve

O banco precisa continuar aceitando escrita se uma máquina morrer, sem acordar ninguém.

Se você só tem dois servidores PostgreSQL com replicação nativa e promote manual:

- alguém precisa decidir quem é o primário;
- a aplicação precisa descobrir o novo IP;
- um split de rede pode deixar dois primários e dados divergentes.

Este projeto amarra essas pontas:

| Necessidade | Como é resolvido |
| --- | --- |
| Quem é o primário? | Patroni + etcd. Só um nó segura o lock de líder. |
| Como a aplicação acha o writer? | Keepalived (VIP) + HAProxy na porta `5000`, com health check `GET /primary`. |
| Quem promove o standby às 3h da manhã? | O próprio Patroni, sozinho, assim que o lock de líder expira. |
| E se os dois nós de banco discordarem? | Um terceiro voto: a **witness**, que roda só etcd. |
| A última transação confirmada pode ser perdida? | Não. `synchronous_mode_strict` só confirma o `COMMIT` depois que o standby síncrono tem o WAL. |

---

## Visão dos componentes

```mermaid
flowchart LR
  subgraph dbpair["Par de bancos"]
    P["Patroni"]
    PG["PostgreSQL 17"]
    P --> PG
  end

  subgraph dcs["DCS"]
    ET["etcd 3.5"]
  end

  subgraph edge["Entrada"]
    KA["Keepalived"]
    HA["HAProxy"]
    KA --> HA
  end

  P <-->|"estado do cluster<br/>lock de líder"| ET
  HA -->|"HTTP :8008<br/>/primary ou /replica"| P
  HA -->|"TCP :5432"| PG
```

| Peça | Onde roda | Papel |
| --- | --- | --- |
| **PostgreSQL 17** | `db1`, `db2` | Banco de dados, com `wal_level=replica`. |
| **Patroni 4.1** | `db1`, `db2` | Supervisor do Postgres: bootstrap, réplica, promote, rewind/reinit. |
| **etcd** | `db1`, `db2`, `witness` | Guarda a configuração do cluster e o lock de líder. Quórum = 2 de 3. |
| **witness** | máquina própria | Terceiro voto. **Sem** PostgreSQL. Sem ela, dois nós de banco empatam. |
| **HAProxy** | `db1` e `db2` (produção) | Manda escrita só para quem responde `200` em `/primary`. |
| **Keepalived** | `db1` e `db2` (produção) | Anuncia um VIP. A aplicação não precisa do IP de cada VM. |
| **watchdog** | `db1`, `db2` (produção) | Reinicia o nó que perde o lock e não consegue demover a tempo. |

---

## Replicação

```mermaid
flowchart LR
  L["Primário"] -->|"slot físico db2<br/>synchronous_commit"| S["Standby síncrono"]
```

- `db1` e `db2` formam um único escopo Patroni (`pg-ha`).
- O líder aceita escrita. O standby aplica WAL por um slot físico com o nome do membro (`db1` / `db2`).
- `synchronous_mode: true` e `synchronous_mode_strict: true`: o `COMMIT` espera o standby síncrono.
- Se esse standby cair, **novas escritas travam**. É o trade-off do RPO zero, não um bug.
- O standby atende consultas somente-leitura na porta `:5001` do HAProxy (`hot_standby=on`).
- Watchdog no Ubuntu: se o Patroni perder o lock e não conseguir demover o Postgres a tempo, o nó reinicia.

---

## O que acontece durante o failover

### Switchover planejado (`patronictl switchover`)

Usado em janela de manutenção. O Patroni só troca se o candidato já for `sync_standby` no DCS.

```mermaid
sequenceDiagram
  autonumber
  participant Ops as Operador
  participant Pat as Patroni
  participant Old as Primário atual
  participant New as Standby síncrono
  participant Hap as HAProxy
  participant App as Aplicação

  Ops->>Pat: switchover --candidate dbX
  Pat->>New: promove
  Pat->>Old: rebaixa para réplica
  Hap->>Pat: GET /primary
  Hap-->>Hap: :5000 aponta para o novo líder
  App->>Hap: reconecta no mesmo endereço
```

### Failover abrupto (crash / `kill` do líder)

```mermaid
sequenceDiagram
  autonumber
  participant App as Aplicação
  participant Hap as HAProxy
  participant Dead as Líder morto
  participant Live as Standby
  participant Etcd as etcd

  App->>Hap: COMMIT
  Dead--xHap: health check falha
  Etcd-->>Live: lock de líder expirou
  Live->>Live: promove o PostgreSQL
  Hap->>Live: GET /primary = 200
  Note over Hap: on-marked-down shutdown-sessions<br/>fecha conexões presas no nó morto
  Note over App: synchronous_mode_strict:<br/>o COMMIT só retorna depois que o nó<br/>morto volta como standby síncrono
```

A promoção em si não exige nenhuma ação do operador. Depois de um crash, o nó antigo pode voltar via `pg_rewind`. Se o rewind não for possível, use `patronictl reinit` para clonar aquele membro a partir do líder atual.

---

## Laboratório Docker

O Compose sobe **o cluster inteiro em uma máquina**. É para aprendizado e CI. **Não** é produção: não há Keepalived/VIP e todos os nós dividem o mesmo host.

Requisitos: Docker Compose v2, Bash e `python3` no host — os scripts leem o JSON `/cluster` do Patroni localmente para saber quando um membro virou de fato o standby síncrono.

```bash
./scripts/lab/reset-lab.sh
./scripts/lab/status.sh
./scripts/lab/setup-app.sh
./scripts/lab/test-switchover.sh
./scripts/lab/test-failover.sh
```

O teste completo (reset + switchover + kill do líder) é:

```bash
./scripts/lab/test-ha.sh
```

O `test-failover.sh` mata o container do líder e depois verifica que o Patroni promoveu o standby sozinho, que a linha já confirmada sobreviveu e que o HAProxy `:5000` aceita escrita de novo.

### O que sobe

| Serviço | Papel | Porta no host |
| --- | --- | --- |
| `etcd1`, `etcd2`, `etcd3` | Quórum. O `etcd3` é a witness | interno |
| `db1`, `db2` | Patroni + PostgreSQL 17 | interno |
| `haproxy` | escrita / leitura | `127.0.0.1:15000` e `:15001` |

```mermaid
flowchart LR
  subgraph host["Sua máquina"]
    C1["psql :15000<br/>escrita"]
    C2["psql :15001<br/>leitura"]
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

Exemplos de conexão:

```bash
psql "host=127.0.0.1 port=15000 user=postgres dbname=appdb"   # escrita
psql "host=127.0.0.1 port=15001 user=postgres dbname=appdb"   # leitura
```

Se essas portas do host já estiverem ocupadas, copie `.env.example` para `.env` e mude `WRITE_PORT` / `READ_PORT`. O Compose lê o arquivo sozinho; nada mais precisa ser editado.

As senhas do laboratório estão em `scripts/lab/lib.sh` (`postgres_pass`). São valores de demonstração. Não use em produção.

---

## Produção Ubuntu

Três máquinas. Runbook completo: [docs/production.md](docs/production.md). Arquitetura: [docs/architecture.md](docs/architecture.md).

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
  P1 <-->|"streaming síncrono"| P2
```

| Nó | Software |
| --- | --- |
| `db1` | PostgreSQL 17, Patroni, etcd, HAProxy, Keepalived |
| `db2` | o mesmo |
| `witness` | só etcd |

Decisões já embutidas nos scripts:

- PostgreSQL 17 e Patroni 4.1+
- `synchronous_mode_strict` (RPO zero)
- TLS para etcd e PostgreSQL
- watchdog obrigatório
- instalação limpa mais restore; **não** é conversão in-place de um cluster Debian existente

Ordem resumida (detalhe em [docs/production.md](docs/production.md)):

```bash
# em db1, db2 e witness
sudo ./ubuntu/install-env.sh ubuntu/env.example
sudo nano /etc/pg-patroni-ha/env
sudo bash ubuntu/patroni/setup-etcd.sh

# witness
sudo bash ubuntu/patroni/setup-witness.sh

# db1 e db2
sudo bash ubuntu/patroni/setup-patroni-node.sh
sudo bash ubuntu/patroni/bootstrap-cluster.sh   # só no primeiro nó
sudo bash ubuntu/patroni/join-replica.sh        # segundo nó
sudo bash ubuntu/patroni/apply-dcs-tuning.sh    # só no líder atual
sudo bash ubuntu/patroni/setup-haproxy.sh
sudo bash ubuntu/patroni/setup-keepalived.sh
sudo bash ubuntu/monitor/install-cron.sh
```

Coloque os certificados em `/etc/pg-patroni-ha/tls/` **antes** de rodar os scripts. A lista SAN do certificado do PostgreSQL precisa incluir o hostname do VIP e os dois hostnames de banco.

---

## Operação do dia a dia

```bash
sudo bash ubuntu/patroni/status.sh
sudo bash ubuntu/patroni/switchover.sh db2
sudo bash ubuntu/patroni/failover.sh db2
sudo bash ubuntu/patroni/reinit-member.sh db1
sudo bash ubuntu/monitor/check-all.sh
```

Use o `switchover.sh` quando o líder atual está saudável e você escolhe o momento. Use o `failover.sh` só quando o líder já se foi e o Patroni não moveu sozinho.

O `check-all.sh` roda no cron a cada 5 minutos e despacha conforme o `NODE_ROLE`. As checagens individuais — `check-etcd.sh`, `check-patroni-cluster.sh`, `check-vip.sh` — podem ser rodadas na mão contra um nó só; veja o que cada uma verifica em [docs/production.md](docs/production.md#monitoring).

---

## Limites e trade-offs deliberados

- **RPO zero trava escrita** quando não há standby síncrono. Se a prioridade for "continuar escrevendo mesmo sozinho", este desenho é o errado.
- Perder a witness **e** um nó de banco ao mesmo tempo perde o quórum. O sobrevivente fica sem lock e não vira primário. Isso é intencional.
- Replicação **não** é backup. Use pgBackRest (ou equivalente) para PITR.
- Keepalived/VRRP precisa de rede L2 real. O laboratório Docker não testa o VIP.
- O HAProxy termina o TCP: o PostgreSQL enxerga o IP do proxy, não o do cliente. Restrinja o CIDR da aplicação no firewall/HAProxy além do `pg_hba`.
- Isto é HA local em uma rede L2. Não sobrevive à perda do site inteiro.
- Este repositório não migra um Postgres de produção existente. Ele cria um cluster novo, restaura um backup validado no líder e depois junta o standby.

---

## Estrutura do repositório

```text
README.md                  Documentação em inglês
README.pt-BR.md            Documentação em português
Dockerfile                 Imagem do laboratório: Patroni + PostgreSQL 17
docker-compose.yml         Laboratório
lab/patroni/               Config do Patroni no laboratório + entrypoint
lab/haproxy/               HAProxy do laboratório
scripts/lab/               Reset, status, setup da aplicação, testes de HA
ubuntu/patroni/            etcd, Patroni, HAProxy, Keepalived, switchover
ubuntu/monitor/            Checagens por cron
docs/architecture.md       Replicação, quórum, o que o Patroni não faz
docs/production.md         Runbook Ubuntu
```

O CI (`.github/workflows/ci.yml`) valida Bash/ShellCheck/Compose e roda o `test-ha.sh`.

---

## Licença

MIT. Veja [LICENSE](LICENSE).
