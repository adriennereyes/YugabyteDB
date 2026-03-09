# Geo-Distributed YugabyteDB Architecture

Comprehensive guide to the geo-distributed YugabyteDB deployment architecture for the global monitoring system. Covers infrastructure layout, replication mechanics, geo-partitioning, data flows, performance characteristics, configuration, operational procedures, and known gotchas.

---

## 1. System Overview

### What the System Does

A global monitoring platform that:
- **Ingests alerts** from multiple external providers (Datadog, PagerDuty, Nagios, etc.) at high throughput (10,000+ alerts/sec globally)
- **Displays alerts** to operators via a frontend dashboard that fetches data frequently
- **Enables operators** to action alerts (acknowledge, escalate, resolve)
- **Operates across countries** — operators in each country primarily handle their own alerts, but support other countries during off-hours

### Why the Database Architecture Matters

At 10,000 alerts/sec, the database is the bottleneck. The wrong architecture means:
- Writes that can't keep up with ingestion volume
- Reads that are too slow for a responsive dashboard
- Race conditions where two operators action the same alert simultaneously

---

## 2. Infrastructure Layout

### Physical Architecture

Three regional Kubernetes clusters, each serving multiple countries:

```
Americas K8s Cluster              EU K8s Cluster                 APAC K8s Cluster
(serves US, Canada, Brazil)       (serves DE, GB, FR)            (serves JP, AU, SG)
┌───────────────────────┐        ┌───────────────────────┐      ┌───────────────────────┐
│                       │        │                       │      │                       │
│  YB Master-1          │        │  YB Master-2          │      │  YB Master-3          │
│                       │        │                       │      │                       │
│  TServer-1            │        │  TServer-4            │      │  TServer-7            │
│  TServer-2            │        │  TServer-5            │      │  TServer-8            │
│  TServer-3            │        │  TServer-6            │      │  TServer-9            │
│                       │        │                       │      │                       │
│  NGINX Ingress        │        │  NGINX Ingress        │      │  NGINX Ingress        │
│  ├─ Master UI         │        │  ├─ Master UI         │      │  ├─ Master UI         │
│  ├─ YSQL (5433)       │        │  ├─ YSQL (5433)       │      │  ├─ YSQL (5433)       │
│  └─ YCQL (9042)       │        │  └─ YCQL (9042)       │      │  └─ YCQL (9042)       │
│                       │        │                       │      │                       │
└───────────┬───────────┘        └───────────┬───────────┘      └───────────┬───────────┘
            │                                │                               │
            └────────────────────────────────┼───────────────────────────────┘
                                             │
                              Network connectivity (VPN /
                              dedicated links between DCs)
```

### Component Summary

| Component | Per Region | Total | Purpose |
|-----------|-----------|-------|---------|
| YB Master | 1 | 3 | Metadata management (tablet locations, schema) |
| YB TServer | 3 | 9 | Data storage and query processing |
| NGINX Ingress | 1 | 3 | HTTP routing (UI) + TCP routing (YSQL/YCQL) |
| K8s Cluster | 1 | 3 | Container orchestration |

### Why 3 TServers Per Region

- Enables **RF=3 within a single region** when combined with geo-partitioning
- All 3 data copies stay local — Raft consensus completes in ~2ms instead of ~150ms
- Provides fault tolerance within a region (1 tserver can go down)
- Spreads CPU/memory load for higher throughput

### Why Only 1 Master Per Region

Masters handle metadata only (tablet locations, schema, load balancing decisions). They don't store user data. 3 masters total (one per region) provides Raft-based fault tolerance for metadata — if one region goes down, the remaining 2 masters form a majority and keep operating.

---

## 3. Why Geo-Distributed (Not Alternatives)

Four architectures were evaluated. Geo-distributed with geo-partitioning was chosen.

### Option A: RF=3 Cross-Region (No Partitioning) — Rejected

Every write synchronously replicates across all 3 regions via Raft.

```
Write: INSERT alert → Raft to US + EU + APAC → wait for majority → ~150ms

At 10,000 alerts/sec:
  Each write holds a connection for 150ms
  Need ~1,500 concurrent connections
  Massive cross-region network traffic

  DOES NOT SCALE for this workload.
```

**Rejected because**: 150ms per write at 10k alerts/sec requires an impractical number of connections and cross-region bandwidth.

### Option B: RF=3 Local + Geo-Partitioning — Selected

Data is partitioned by country and pinned to the regional tservers. Raft consensus happens locally within the region.

```
Write: INSERT US alert → Raft among 3 US tservers → ~2ms

At 10,000 alerts/sec:
  Each write holds a connection for 2ms
  Need ~20 concurrent connections
  All Raft traffic stays within the region

  SCALES EASILY.
```

**Selected because**: Local writes at 2ms handle 10k alerts/sec with minimal connections. Cross-region reads (off-hours support) at ~300ms are acceptable for the rare case.

### Option C: RF=3 Local + Read Replicas — Not Needed (Yet)

Adds asynchronous read replicas in other regions for fast cross-region reads. Approximately double the infrastructure (6 Terraform environments, separate Helm configs for primaries vs replicas, replication lag monitoring).

**Not needed because**: Off-hours cross-region support is low-volume. 300ms reads are acceptable. Can be added later if cross-region read latency becomes a problem.

### Option D: RF=5 Across Regions — Rejected

5 copies of every write across regions.

```
RF=5 across 3 regions:
  Replica distribution: US(2) + EU(2) + APAC(1)
  Majority = 3 of 5
  Leader(US) + 1 local(US) = 2 — NOT enough for majority
  Still need 1 cross-region ack → STILL ~150ms

  67% more storage and network than RF=3
  Same latency. Only benefit: survives 2 region failures.
```

**Rejected because**: Same latency as RF=3 cross-region, but 67% more storage and network overhead. Surviving 2 simultaneous region failures is overkill.

### Decision Summary

| | Write Latency | At 10k/sec | Storage | Complexity |
|---|---|---|---|---|
| **A: RF=3 cross-region** | ~150ms | 1,500 connections | 3x | Simple |
| **B: RF=3 local + geo-partition** | **~2ms** | **20 connections** | **3x** | **Medium** |
| **C: RF=3 + read replicas** | ~2ms | 20 connections | 3x + replicas | High |
| **D: RF=5 cross-region** | ~150ms | 1,500 connections | 5x | Simple |

---

## 4. How Replication Works

### Raft Consensus (The Core Mechanism)

YugabyteDB uses the Raft consensus protocol to replicate data. This is the same protocol used by etcd, CockroachDB, and TiKV. Every piece of data is stored in a **tablet** (a shard), and each tablet has a Raft group with a leader and followers.

```
Tablet for alerts_us (US alerts):

  TServer-1 (LEADER)      TServer-2 (FOLLOWER)     TServer-3 (FOLLOWER)
  ┌──────────────────┐    ┌──────────────────┐     ┌──────────────────┐
  │ WAL:             │    │ WAL:             │     │ WAL:             │
  │  LSN 1: INSERT.. │    │  LSN 1: INSERT.. │     │  LSN 1: INSERT.. │
  │  LSN 2: UPDATE.. │    │  LSN 2: UPDATE.. │     │  LSN 2: UPDATE.. │
  │  LSN 3: DELETE.. │    │  LSN 3: DELETE.. │     │  LSN 3: DELETE.. │
  └──────────────────┘    └──────────────────┘     └──────────────────┘
         │                        ▲                         ▲
         │    Raft AppendEntries  │                         │
         └────────────────────────┴─────────────────────────┘
```

### Write Path (Step by Step)

```
1. App sends: INSERT INTO alerts (country_code, alert_data)
              VALUES ('US', '{"source":"datadog","msg":"CPU high"}')

2. PostgreSQL partition routing:
   country_code = 'US' → alerts_us partition → americas_space tablespace

3. YB routes to the tablet leader for this row
   (based on hash of primary key, on one of the 3 Americas tservers)

4. Tablet Leader (TServer-1) appends to its WAL

5. Leader sends Raft AppendEntries RPC to followers:
   → TServer-2: "Append this write"    (~0.5ms, same datacenter)
   → TServer-3: "Append this write"    (~0.5ms, same datacenter)

6. Majority responds (Leader + 1 follower = 2 of 3): COMMIT
   Total time: ~2ms

7. App gets: "INSERT 0 1" (success)

8. Third follower eventually catches up (already committed, doesn't block)
```

### Why Majority Is Enough

Raft only requires a **majority** (2 of 3) to commit. This means:
- If 1 tserver is slow or down, writes still complete
- The write latency is determined by the **fastest follower**, not the slowest
- In our setup, all 3 tservers are in the same datacenter, so all are fast (~2ms)

### What Happens During a TServer Failure

```
Normal operation:
  TServer-1 (Leader) + TServer-2 (Follower) + TServer-3 (Follower)
  Majority = 2 of 3 ✓

TServer-3 goes down:
  TServer-1 (Leader) + TServer-2 (Follower)
  Majority = 2 of 3 ✓ (still works, 2 surviving = majority)
  Writes continue at ~2ms

TServer-1 (Leader) goes down:
  TServer-2 or TServer-3 holds a leader election
  New leader elected in ~3-5 seconds
  Writes resume after election
  No data loss (committed writes are on at least 2 tservers)
```

---

## 5. Placement Flags

### What They Do

Placement flags are gflags set on each tserver that tell YugabyteDB **where the tserver is physically located**. They use a three-level hierarchy: `cloud.region.zone`.

```yaml
# Helm values for Americas deployment
gflags:
  master:
    placement_cloud: onprem
    placement_region: americas
    placement_zone: us-east-1
  tserver:
    placement_cloud: onprem
    placement_region: americas
    placement_zone: us-east-1
```

When a tserver starts, it registers with the YB Master: "I am at `onprem.americas.us-east-1`." The master uses this to:
- Track which tservers are in which region
- Make placement decisions for tablet replicas
- Balance leaders across zones

### What They Do NOT Do

**Placement flags do NOT control where data goes.** This is the most common misconception.

```
MISCONCEPTION:
  "I tagged my tserver as region=americas, so all Americas
   alerts will automatically go to this tserver."

  WRONG.

REALITY:
  Placement flags tell YB WHERE the tserver IS.
  Without geo-partitioning, YB hash-distributes data
  RANDOMLY across ALL tservers in ALL regions.

  A US alert could end up on an APAC tserver.
  The country_code column is just data — YB doesn't
  use it for placement decisions unless you set up
  geo-partitioning.
```

### Where They're Configured

Placement flags are **declarative** — they go in Helm values files before deployment:

| Config File | What It Sets |
|---|---|
| `helm/values/americas.yaml` | `placement_region: americas` |
| `helm/values/eu.yaml` | `placement_region: eu` |
| `helm/values/apac.yaml` | `placement_region: apac` |

---

## 6. Geo-Partitioning Deep Dive

### Why It's Needed

Without geo-partitioning, YugabyteDB uses **hash-sharding** on the primary key to distribute data. It hashes the row's primary key and assigns it to a tablet, which could be on any tserver in any region:

```
INSERT INTO alerts VALUES ('aaa', 'US', ...);
  hash('aaa') = 14032 → Tablet 1 → Leader: EU TServer-4    ← US alert in EU!

INSERT INTO alerts VALUES ('bbb', 'DE', ...);
  hash('bbb') = 48211 → Tablet 3 → Leader: APAC TServer-7  ← EU alert in APAC!

YB hashes the primary key and distributes randomly.
It does NOT look at country_code. The column is just data.
```

### The Solution: Tablespaces + Partitions

Geo-partitioning creates a chain that links country codes to physical regions:

```
country_code → partition → tablespace → tservers

'US' → alerts_us → americas_space → Americas TServers (onprem.americas.us-east-1)
'CA' → alerts_ca → americas_space → Americas TServers (same physical location)
'BR' → alerts_br → americas_space → Americas TServers (same physical location)
'DE' → alerts_de → eu_space       → EU TServers (onprem.eu.eu-west-1)
'JP' → alerts_jp → apac_space     → APAC TServers (onprem.apac.apac-tok-1)
```

### SQL Setup

#### Step 1: Create Tablespaces (One Per Region)

Tablespaces map a name to a physical placement rule:

```sql
-- Americas: all 3 replicas on Americas tservers
CREATE TABLESPACE americas_space WITH (
  replica_placement = '{"num_replicas":3, "placement_blocks":[
    {"cloud":"onprem","region":"americas","zone":"us-east-1","min_num_replicas":3}
  ]}'
);

-- EU: all 3 replicas on EU tservers
CREATE TABLESPACE eu_space WITH (
  replica_placement = '{"num_replicas":3, "placement_blocks":[
    {"cloud":"onprem","region":"eu","zone":"eu-west-1","min_num_replicas":3}
  ]}'
);

-- APAC: all 3 replicas on APAC tservers
CREATE TABLESPACE apac_space WITH (
  replica_placement = '{"num_replicas":3, "placement_blocks":[
    {"cloud":"onprem","region":"apac","zone":"apac-tok-1","min_num_replicas":3}
  ]}'
);
```

#### Step 2: Create Partitioned Tables

```sql
CREATE TABLE alerts (
  id UUID DEFAULT gen_random_uuid(),
  country_code TEXT NOT NULL,
  alert_data JSONB,
  severity TEXT NOT NULL DEFAULT 'info',
  status TEXT NOT NULL DEFAULT 'active',
  source TEXT,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  PRIMARY KEY (country_code, id)
) PARTITION BY LIST (country_code);
```

**Important**: `country_code` MUST be part of the primary key for partitioning to work. See Gotchas section.

#### Step 3: Create Partitions Per Country

```sql
-- Americas (all use americas_space)
CREATE TABLE alerts_us PARTITION OF alerts FOR VALUES IN ('US') TABLESPACE americas_space;
CREATE TABLE alerts_ca PARTITION OF alerts FOR VALUES IN ('CA') TABLESPACE americas_space;
CREATE TABLE alerts_br PARTITION OF alerts FOR VALUES IN ('BR') TABLESPACE americas_space;

-- EU (all use eu_space)
CREATE TABLE alerts_de PARTITION OF alerts FOR VALUES IN ('DE') TABLESPACE eu_space;
CREATE TABLE alerts_gb PARTITION OF alerts FOR VALUES IN ('GB') TABLESPACE eu_space;
CREATE TABLE alerts_fr PARTITION OF alerts FOR VALUES IN ('FR') TABLESPACE eu_space;

-- APAC (all use apac_space)
CREATE TABLE alerts_jp PARTITION OF alerts FOR VALUES IN ('JP') TABLESPACE apac_space;
CREATE TABLE alerts_au PARTITION OF alerts FOR VALUES IN ('AU') TABLESPACE apac_space;
CREATE TABLE alerts_sg PARTITION OF alerts FOR VALUES IN ('SG') TABLESPACE apac_space;
```

### Result

```
Americas TServers            EU TServers               APAC TServers
┌──────────────────┐        ┌──────────────────┐      ┌──────────────────┐
│ americas_space:  │        │ eu_space:        │      │ apac_space:      │
│                  │        │                  │      │                  │
│  alerts_us (US)  │        │  alerts_de (DE)  │      │  alerts_jp (JP)  │
│  alerts_ca (CA)  │        │  alerts_gb (GB)  │      │  alerts_au (AU)  │
│  alerts_br (BR)  │        │  alerts_fr (FR)  │      │  alerts_sg (SG)  │
│                  │        │                  │      │                  │
│  All 3 copies    │        │  All 3 copies    │      │  All 3 copies    │
│  of each country │        │  of each country │      │  of each country │
│  are HERE        │        │  are HERE        │      │  are HERE        │
│  (RF=3 local)    │        │  (RF=3 local)    │      │  (RF=3 local)    │
└──────────────────┘        └──────────────────┘      └──────────────────┘
```

---

## 7. Multi-Country Per Region

### Country-to-Region Mapping

Each regional K8s cluster serves multiple countries. All countries in a region share the same tservers and tablespace.

| Region | K8s Cluster | Countries | Tablespace |
|--------|------------|-----------|------------|
| Americas | Americas K8s | US, CA, BR | `americas_space` |
| EU | EU K8s | DE, GB, FR | `eu_space` |
| APAC | APAC K8s | JP, AU, SG | `apac_space` |

### Within-Region Cross-Country Access

Countries in the same region can access each other's data at local speed because the data is on the same tservers:

```
Canadian operator reads US alerts:
  SELECT * FROM alerts WHERE country_code = 'US';
  → alerts_us partition → americas_space → Americas tservers
  → DATA IS RIGHT HERE (same tservers as Canadian data)
  → Latency: ~2ms ✓

Brazilian operator reads all Americas alerts:
  SELECT * FROM alerts WHERE country_code IN ('US', 'CA', 'BR');
  → All 3 partitions → all in americas_space → same tservers
  → Latency: ~2ms ✓
```

### Cross-Region Access (Off-Hours)

Countries in different regions access each other's data via cross-region routing:

```
German operator reads US alerts (off-hours support):
  SELECT * FROM alerts WHERE country_code = 'US';
  → alerts_us → americas_space → Americas tservers
  → EU tserver routes query to Americas tserver
  → Latency: ~300ms (150ms each way)
```

---

## 8. Data Flow: Writes

### Local Write (Normal Operation — 90% of Traffic)

```
Alert ingested from Datadog for US:

t=0ms    App (Americas): INSERT INTO alerts (country_code, alert_data)
                         VALUES ('US', '{"source":"datadog","msg":"CPU high"}')
             │
             ▼
t=0ms    PostgreSQL partition routing:
         country_code='US' → alerts_us → americas_space
             │
             ▼
t=0ms    Routed to tablet leader on Americas TServer-1
             │
             ├──→ Americas TServer-2 (Raft follower): "Append" → OK (~0.5ms)
             ├──→ Americas TServer-3 (Raft follower): "Append" → OK (~0.5ms)
             │
             ▼
t=1ms    Majority (2 of 3): COMMIT
             │
             ▼
t=2ms    App gets: "INSERT 0 1"

Total: ~2ms. All Raft traffic stays within the Americas datacenter.
```

### Cross-Region Write (Off-Hours — 10% of Traffic)

```
EU operator escalates a US alert during off-hours:

t=0ms    App (EU): UPDATE alerts SET status='escalated'
                   WHERE id='alert-42' AND country_code='US'
             │
             ▼
t=0ms    Partition routing: country_code='US' → alerts_us → americas_space
             │
             ▼
t=0ms    EU TServer-4: "This data is on Americas tservers. Forwarding."
             │
             ──── 150ms network (EU → Americas) ────
             │
             ▼
t=150ms  Americas TServer-1 (tablet leader): Raft consensus
             │
             ├──→ TServer-2: OK (~0.5ms)
             ├──→ TServer-3: OK (~0.5ms)
             │
             ▼
t=151ms  COMMIT
             │
             ──── 150ms network (Americas → EU) ────
             │
             ▼
t=301ms  App (EU) gets: "UPDATE 1"

Total: ~300ms. Acceptable for low-volume off-hours operations.
```

---

## 9. Data Flow: Reads

### Local Read (Same Country — Fastest)

```
US operator dashboard: SELECT * FROM alerts
                       WHERE country_code = 'US' AND status = 'active'
                       ORDER BY created_at DESC LIMIT 50
    │
    ▼
  Partition pruning: only scans alerts_us (ignores all other partitions)
    │
    ▼
  Tablet leader is on Americas TServer-1 (local)
    │
    ▼
  Read directly from local storage: ~2ms
```

### Within-Region Cross-Country Read (Same Speed)

```
Canadian operator reads Brazilian alerts:
  SELECT * FROM alerts WHERE country_code = 'BR' AND severity = 'critical'
    │
    ▼
  alerts_br → americas_space → Americas tservers (SAME datacenter)
    │
    ▼
  ~2ms (data is on the same tservers)
```

### Cross-Region Read (Off-Hours)

```
EU operator reads US alerts:
  SELECT * FROM alerts WHERE country_code = 'US'
    │
    ▼
  alerts_us → americas_space → Americas tservers
    │
    ▼
  EU tserver forwards to Americas: ~300ms round-trip
```

### Follower Reads (Optional Optimization)

For dashboards where milliseconds of staleness are acceptable:

```sql
-- Enable follower reads for this session
SET yb_read_from_followers = true;
SET yb_follower_read_staleness_ms = 5000;  -- accept up to 5 seconds stale

-- Now reads come from the nearest replica, even if it's a follower
SELECT * FROM alerts WHERE country_code = 'US';  -- reads from local follower
```

This is useful in Option A (RF=3 cross-region where every region has a copy). In our geo-partitioned setup (Option B), follower reads only help within the same region (since there are no replicas in other regions).

---

## 10. Performance at 10,000 Alerts/Sec

### Write Throughput Math

```
Geo-partitioned (our setup):
  Write latency: ~2ms per insert
  1 connection can do: 1000ms / 2ms = 500 writes/sec
  For 10,000 writes/sec: 10,000 / 500 = 20 concurrent connections

  Distributed across 3 regions:
    Americas: ~3,300 alerts/sec → 7 connections
    EU:       ~3,300 alerts/sec → 7 connections
    APAC:     ~3,300 alerts/sec → 7 connections

  EASILY manageable.

Cross-region RF=3 (rejected Option A):
  Write latency: ~150ms per insert
  1 connection can do: 1000ms / 150ms = 6.67 writes/sec
  For 10,000 writes/sec: 10,000 / 6.67 = 1,500 concurrent connections

  Plus massive cross-region network traffic:
    10,000 writes/sec × 2 Raft RPCs = 20,000 cross-region RPCs/sec
    Each carrying ~1KB payload = ~20 MB/sec cross-region bandwidth

  IMPRACTICAL at this scale.
```

### Read Throughput

```
Dashboard refresh (per operator):
  ~10 queries per refresh × refresh every 5 seconds = 2 queries/sec/operator

  50 operators per region × 2 queries/sec = 100 queries/sec/region

  At ~2ms per local read:
    100 queries/sec × 2ms = 0.2 seconds of tserver time per second

  NEGLIGIBLE load. Reads are not the bottleneck.
```

### Network Bandwidth

```
Geo-partitioned:
  All Raft traffic stays within the region
  3,300 writes/sec × 2 Raft RPCs × ~1KB = ~6.6 MB/sec intra-region
  Cross-region traffic: only off-hours queries (~negligible)

Cross-region RF=3:
  10,000 writes/sec × 2 cross-region Raft RPCs × ~1KB = ~20 MB/sec cross-region
  Sustained 24/7 over international links
```

---

## 11. Where Configuration Lives

### Configuration Layer Map

```
DECLARATIVE (configured before deployment):
┌─────────────────────────────────────────────────────────────────┐
│                                                                 │
│  Helm Values (gflags)          Terraform (environments)         │
│  ┌─────────────────────┐      ┌──────────────────────────┐     │
│  │ common.yaml          │      │ americas/terraform.tfvars │     │
│  │  ysql_max_conn: 300  │      │  kube_context: k8s-amer  │     │
│  │  deadlock_det: true  │      │  master_replicas: 1      │     │
│  │                      │      │  tserver_replicas: 3     │     │
│  │ americas.yaml        │      │                          │     │
│  │  placement_cloud:    │      │ eu/terraform.tfvars      │     │
│  │    onprem            │      │  kube_context: k8s-eu    │     │
│  │  placement_region:   │      │  master_replicas: 1      │     │
│  │    americas          │      │  tserver_replicas: 3     │     │
│  │  placement_zone:     │      │                          │     │
│  │    us-east-1         │      │ apac/terraform.tfvars    │     │
│  │                      │      │  kube_context: k8s-apac  │     │
│  │ eu.yaml              │      │  master_replicas: 1      │     │
│  │  placement_region:   │      │  tserver_replicas: 3     │     │
│  │    eu                │      └──────────────────────────┘     │
│  │                      │                                       │
│  │ apac.yaml            │                                       │
│  │  placement_region:   │                                       │
│  │    apac              │                                       │
│  └─────────────────────┘                                        │
│                                                                 │
└─────────────────────────────────────────────────────────────────┘

POST-DEPLOYMENT (requires running clusters):
┌─────────────────────────────────────────────────────────────────┐
│                                                                 │
│  yb-admin (1 command)          SQL DDL (tablespaces+partitions) │
│  ┌─────────────────────┐      ┌──────────────────────────┐     │
│  │ modify_placement_   │      │ CREATE TABLESPACE        │     │
│  │   info              │      │   americas_space ...     │     │
│  │ onprem.americas.    │      │                          │     │
│  │   us-east-1,        │      │ CREATE TABLE alerts      │     │
│  │ onprem.eu.          │      │   PARTITION BY LIST      │     │
│  │   eu-west-1,        │      │   (country_code)         │     │
│  │ onprem.apac.        │      │                          │     │
│  │   apac-tok-1        │      │ CREATE TABLE alerts_us   │     │
│  │ 3                   │      │   PARTITION OF alerts    │     │
│  │                     │      │   FOR VALUES IN ('US')   │     │
│  │ (tells master the   │      │   TABLESPACE             │     │
│  │  cluster topology)  │      │     americas_space       │     │
│  └─────────────────────┘      └──────────────────────────┘     │
│                                                                 │
└─────────────────────────────────────────────────────────────────┘
```

### Deployment Order

```
1. Deploy Americas cluster:  terraform apply (in americas/ environment)
2. Deploy EU cluster:        terraform apply (in eu/ environment)
3. Deploy APAC cluster:      terraform apply (in apac/ environment)
4. Set cluster placement:    yb-admin modify_placement_info ...
5. Create tablespaces:       SQL DDL (once, via any tserver)
6. Create tables:            SQL DDL with partitioning
7. App connects and writes:  data automatically routes to correct region
```

---

## 12. Operational Procedures

### Adding a New Country to an Existing Region

When Mexico joins the Americas monitoring system:

```sql
-- One SQL statement. No infrastructure changes.
CREATE TABLE alerts_mx PARTITION OF alerts
  FOR VALUES IN ('MX') TABLESPACE americas_space;

-- Repeat for every partitioned table:
CREATE TABLE alert_actions_mx PARTITION OF alert_actions
  FOR VALUES IN ('MX') TABLESPACE americas_space;
```

No Terraform changes. No Helm changes. No restarts. The app code doesn't change — it just starts inserting with `country_code = 'MX'` and data routes automatically.

### Adding a New Table

Every table with country-specific data needs the same partitioning pattern:

```sql
-- Example: alert_actions table
CREATE TABLE alert_actions (
  id UUID DEFAULT gen_random_uuid(),
  alert_id UUID NOT NULL,
  country_code TEXT NOT NULL,
  action TEXT NOT NULL,
  operator_id UUID,
  notes TEXT,
  created_at TIMESTAMPTZ DEFAULT now(),
  PRIMARY KEY (country_code, id)
) PARTITION BY LIST (country_code);

-- One partition per country, mapped to its region's tablespace
CREATE TABLE alert_actions_us PARTITION OF alert_actions FOR VALUES IN ('US') TABLESPACE americas_space;
CREATE TABLE alert_actions_ca PARTITION OF alert_actions FOR VALUES IN ('CA') TABLESPACE americas_space;
CREATE TABLE alert_actions_br PARTITION OF alert_actions FOR VALUES IN ('BR') TABLESPACE americas_space;
CREATE TABLE alert_actions_de PARTITION OF alert_actions FOR VALUES IN ('DE') TABLESPACE eu_space;
CREATE TABLE alert_actions_gb PARTITION OF alert_actions FOR VALUES IN ('GB') TABLESPACE eu_space;
CREATE TABLE alert_actions_fr PARTITION OF alert_actions FOR VALUES IN ('FR') TABLESPACE eu_space;
CREATE TABLE alert_actions_jp PARTITION OF alert_actions FOR VALUES IN ('JP') TABLESPACE apac_space;
CREATE TABLE alert_actions_au PARTITION OF alert_actions FOR VALUES IN ('AU') TABLESPACE apac_space;
CREATE TABLE alert_actions_sg PARTITION OF alert_actions FOR VALUES IN ('SG') TABLESPACE apac_space;
```

Tables that are NOT country-specific (e.g., global config, user accounts) can be created normally without partitioning:

```sql
-- Global table — no partitioning needed
-- Gets hash-distributed across all regions (fine for small/medium tables)
CREATE TABLE system_config (
  key TEXT PRIMARY KEY,
  value JSONB
);
```

### Adding a New Region

Adding a 4th region (e.g., Middle East) requires infrastructure changes:

```
1. Provision new K8s cluster for Middle East
2. Create Terraform environment: terraform/environments/middle-east/
3. Create Helm values: helm/values/middle-east.yaml (with placement flags)
4. Deploy: terraform apply
5. Update cluster placement:
   yb-admin modify_placement_info \
     onprem.americas.us-east-1,onprem.eu.eu-west-1,\
     onprem.apac.apac-tok-1,onprem.me.me-central-1 \
     3
6. Create new tablespace:
   CREATE TABLESPACE me_space WITH (
     replica_placement = '{"num_replicas":3, "placement_blocks":[
       {"cloud":"onprem","region":"me","zone":"me-central-1","min_num_replicas":3}
     ]}'
   );
7. Create partitions for ME countries:
   CREATE TABLE alerts_ae PARTITION OF alerts FOR VALUES IN ('AE') TABLESPACE me_space;
   CREATE TABLE alerts_sa PARTITION OF alerts FOR VALUES IN ('SA') TABLESPACE me_space;
```

---

## 13. Gotchas and Complexities

### 1. Primary Key Must Include the Partition Column

```sql
-- THIS WILL FAIL:
CREATE TABLE alerts (
  id UUID PRIMARY KEY,        -- ← partition column not in PK
  country_code TEXT NOT NULL,
  ...
) PARTITION BY LIST (country_code);
-- ERROR: insufficient columns in PRIMARY KEY constraint definition

-- CORRECT:
CREATE TABLE alerts (
  id UUID,
  country_code TEXT NOT NULL,
  ...
  PRIMARY KEY (country_code, id)  -- ← country_code MUST be in PK
) PARTITION BY LIST (country_code);
```

**Why**: PostgreSQL (and YugabyteDB) requires the partition key to be part of the primary key so it can route queries to the correct partition. This means every query that looks up by `id` must also include `country_code`:

```sql
-- SLOW (scans all partitions — doesn't know which country):
SELECT * FROM alerts WHERE id = 'some-uuid';

-- FAST (goes directly to the correct partition):
SELECT * FROM alerts WHERE country_code = 'US' AND id = 'some-uuid';
```

**Impact on your app**: Every API endpoint and query must include `country_code`. Design your API to always pass the country context.

### 2. Cross-Region JOINs Are Slow

```sql
-- This JOIN crosses regions if the operator and alert are in different countries:
SELECT a.*, o.name
FROM alerts a
JOIN operators o ON a.operator_id = o.id
WHERE a.country_code = 'US';

-- If the operators table is NOT geo-partitioned, its data could be on any tserver.
-- If it IS geo-partitioned, the operator might be in EU but the alert in US.

-- Best practice: denormalize or partition both tables by the same key.
```

**Mitigation**: Either partition all related tables by the same `country_code`, or denormalize (store operator name directly in the alerts table).

### 3. Foreign Keys Across Partitions Are Not Supported

```sql
-- THIS DOES NOT WORK in YugabyteDB with partitioned tables:
CREATE TABLE alert_actions (
  ...
  alert_id UUID REFERENCES alerts(id),  -- ← FAILS
  ...
) PARTITION BY LIST (country_code);

-- REASON: Foreign keys cannot reference partitioned tables in YB.
```

**Mitigation**: Enforce referential integrity in the application layer, or use the same `(country_code, id)` composite key pattern consistently so both tables are co-located.

### 4. Schema Changes Must Account for Partitions

```sql
-- Adding a column to a partitioned table adds it to ALL partitions:
ALTER TABLE alerts ADD COLUMN priority INTEGER DEFAULT 0;
-- This works — applies to all partitions automatically.

-- But adding a NEW partition after schema changes requires the new schema:
CREATE TABLE alerts_mx PARTITION OF alerts FOR VALUES IN ('MX') TABLESPACE americas_space;
-- This inherits the current schema including the new column. OK.

-- GOTCHA: If you ALTER a partition directly (not the parent), other partitions
-- won't get the change. Always ALTER the parent table.
```

### 5. Network Connectivity Between K8s Clusters

```
All tservers and masters must be able to reach each other directly.

Americas TServer-1 (10.0.1.5:9100) ◄──► EU TServer-4 (10.0.2.8:9100)
Americas TServer-1 (10.0.1.5:9100) ◄──► APAC TServer-7 (10.0.3.2:9100)

Required ports:
  7100: Master RPC
  9100: TServer RPC

This requires:
  - VPN tunnel or dedicated link between datacenters
  - Routable pod IPs across clusters (or host-network mode)
  - Firewall rules allowing the above ports
  - Low enough latency for Raft heartbeats (< 5 seconds)

This is often the HARDEST part of the setup — not YugabyteDB
configuration, but the network infrastructure between regions.
```

### 6. Clock Synchronization

```
YugabyteDB uses hybrid logical clocks (HLC) for transaction ordering.
Clocks across regions MUST be synchronized within a bounded skew.

Requirements:
  - NTP or chrony configured on all nodes
  - Max clock skew: default 500ms (configurable via --max_clock_skew_usec)
  - If clocks drift beyond this, YB will reject transactions

In practice:
  - On-prem: ensure NTP is configured and monitored
  - Cloud: usually handled automatically
  - Monitor with: yb-admin get_universe_config (check clock skew warnings)
```

### 7. Partition Pruning Requires the Partition Key in the Query

```sql
-- GOOD: Partition pruning — only scans alerts_us
SELECT * FROM alerts WHERE country_code = 'US' AND status = 'active';

-- BAD: No partition pruning — scans ALL 9 partitions across ALL regions
SELECT * FROM alerts WHERE status = 'active';

-- BAD: No partition pruning — scans ALL partitions
SELECT * FROM alerts WHERE id = 'some-uuid';

-- GOOD: Pruning works — scans only alerts_us
SELECT * FROM alerts WHERE country_code = 'US' AND id = 'some-uuid';
```

**Impact**: Every query on a partitioned table should include `country_code` in the WHERE clause. Without it, the query scans all partitions across all regions (extremely slow at scale). Design your application to always pass the country context.

### 8. Unpartitioned Data in a Geo-Distributed Cluster

Tables without geo-partitioning get hash-distributed across ALL tservers in ALL regions:

```sql
CREATE TABLE system_config (key TEXT PRIMARY KEY, value JSONB);
-- Tablets for this table will be spread across Americas, EU, APAC

-- Reading this table from any region might hit a cross-region tablet
-- For small, rarely-updated tables: this is fine
-- For large, frequently-accessed tables: consider partitioning or
-- using a single-region tablespace
```

### 9. Tablet Splitting Under Load

As data grows, YugabyteDB automatically splits tablets when they exceed a size threshold (default: 10 GB). With geo-partitioning, new tablets from a split inherit the tablespace placement — they stay in the same region. This is automatic and generally safe, but be aware:

- Tablet splits cause brief pauses (~100ms) during the split operation
- More tablets = more Raft groups = more memory overhead per tserver
- Monitor tablet count: `yb-admin list_tablets <table_name>`

### 10. Monitoring and Alerting (Meta)

Your monitoring system needs to monitor itself. Key YugabyteDB metrics to track:

```
Cluster health:
  - yb-admin list_all_tablet_servers (all tservers healthy?)
  - yb-admin get_universe_config (placement config correct?)

Per-tserver:
  - Tablet count and leader count
  - RPC latency (p99)
  - WAL write latency
  - RocksDB compaction pending bytes

Per-table:
  - Read/write latency (p50, p99)
  - Rows read/written per second
  - Tablet count

Cluster-wide:
  - Cross-region RPC count (should be near zero with geo-partitioning)
  - Clock skew between regions
  - Under-replicated tablets (should be zero)
```

---

## 14. Architecture Decision Summary

### Final Comparison

| | Option A | Option B (Selected) | Option C | Option D |
|---|---|---|---|---|
| | RF=3 cross-region | RF=3 local + geo-partition | RF=3 + read replicas | RF=5 cross-region |
| **Write latency** | ~150ms | **~2ms** | ~2ms | ~150ms |
| **Local read** | ~2ms (follower) / ~150ms (strong) | **~2ms** | ~2ms | ~2ms (follower) / ~150ms (strong) |
| **Cross-region read** | ~2ms (follower) / ~150ms (strong) | ~300ms | ~2ms (from replica) | ~2ms (follower) / ~150ms (strong) |
| **At 10k writes/sec** | 1,500 connections | **20 connections** | 20 connections | 1,500 connections |
| **Storage** | 3x | **3x** | 3x + replica copies | 5x |
| **Cross-region bandwidth** | ~20 MB/sec constant | **~0 (only off-hours)** | ~20 MB/sec (replica sync) | ~33 MB/sec constant |
| **Survives region failure** | Yes (1 region) | No (data in 1 region) | Yes (read replicas have copies) | Yes (2 regions) |
| **Complexity** | Simple | **Medium** | High | Simple |
| **Off-hours support** | Fast | Slower (~300ms) | Fast | Fast |

### Why Option B for the Monitoring System

1. **10,000 alerts/sec demands local writes** — cross-region Raft at 150ms is impractical at this volume
2. **Alerts are country-specific 90% of the time** — optimizing for the common case (local operations) makes sense
3. **Off-hours cross-country support at 300ms is acceptable** — operators won't notice the difference when clicking through a dashboard
4. **Medium complexity is manageable** — the main overhead is writing SQL partitions per table, which is straightforward and well-documented
5. **RF=3 within a region provides fault tolerance** — any single tserver in a region can go down without data loss or downtime
6. **Can add read replicas later (Option C)** if cross-region read latency becomes a measured problem
