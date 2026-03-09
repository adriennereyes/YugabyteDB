# Geo-Distributed YugabyteDB Architecture

Comprehensive guide to the geo-distributed YugabyteDB deployment architecture for the global monitoring system. Covers infrastructure layout, replication mechanics, geo-partitioning, data flows, performance characteristics, configuration, operational procedures, and known gotchas.

---

## 1. System Overview

### What the System Does

A global monitoring platform that:
- **Ingests alerts** from multiple external providers (Datadog, PagerDuty, Nagios, etc.) via periodic hydration (~30,000 alerts every 30 seconds, ~1,000 alerts/sec sustained)
- **Displays alerts** to operators via a frontend dashboard that fetches data frequently
- **Enables operators** to action alerts (acknowledge, escalate, resolve)
- **Operates across countries** — operators in each country primarily handle their own alerts, but support other countries during off-hours

### Why the Database Architecture Matters

At 1,000 alerts/sec with cross-region visibility requirements, the database architecture determines:
- Whether writes can keep up with ingestion volume during burst hydration cycles
- Whether cross-region reads are fast enough for responsive off-hours dashboards
- Whether the system survives a region failure without data loss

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

- Enables **RF=3 local majority** for geo-partitioned writes — Raft consensus completes in ~2ms
- The 3 local replicas form a Raft majority (3 of 5 in RF=5) without waiting for cross-region acks
- Provides fault tolerance within a region (1 tserver can go down)
- Spreads CPU/memory load for higher throughput

### Why Only 1 Master Per Region

Masters handle metadata only (tablet locations, schema, load balancing decisions). They don't store user data. 3 masters total (one per region) provides Raft-based fault tolerance for metadata — if one region goes down, the remaining 2 masters form a majority and keep operating.

### How Clusters Know About Each Other

This is **one YugabyteDB cluster** deployed across three Kubernetes clusters, not three independent clusters. All nodes register with the same master quorum via the `master_addresses` gflag.

Every master and tserver is configured with the addresses of **all** masters:

```yaml
# In common.yaml (shared by all regions)
gflags:
  master:
    master_addresses: "10.1.0.10:7100,10.2.0.10:7100,10.3.0.10:7100"
  tserver:
    master_addresses: "10.1.0.10:7100,10.2.0.10:7100,10.3.0.10:7100"
```

Since these are separate K8s clusters, the addresses must be **routable IPs** (not K8s service DNS) reachable across datacenters via VPN or dedicated links. Each node also sets `server_broadcast_addresses` to advertise its routable IP.

At startup, each tserver registers with the master leader: "I exist at `<ip>:<port>`, my placement is `onprem.<region>.<zone>`." The master maintains a catalog of all tservers and a tablet directory mapping every tablet to its replica locations. When a tserver needs data from another region, it looks up the tablet directory and sends an RPC directly to the remote tserver.

```
Master's Tablet Directory:
┌──────────────┬──────────┬─────────────────────────────────────┐
│ Tablet       │ Table    │ Replicas (★ = leader)               │
├──────────────┼──────────┼─────────────────────────────────────┤
│ tablet-a1    │ alerts_us│ ts-1★, ts-2, ts-3, ts-4, ts-7      │
│ tablet-e1    │ alerts_de│ ts-4★, ts-5, ts-6, ts-1, ts-7      │
│ tablet-p1    │ alerts_jp│ ts-7★, ts-8, ts-9, ts-1, ts-4      │
└──────────────┴──────────┴─────────────────────────────────────┘
```

---

## 3. Why RF=5 Geo-Partitioned (Not Alternatives)

Four architectures were evaluated. RF=5 with leader preference and geo-partitioning was chosen.

### Option A: RF=3 Cross-Region (No Partitioning) — Rejected

Every write synchronously replicates across all 3 regions via Raft.

```
Write: INSERT alert → Raft to US + EU + APAC → wait for majority → ~150ms

At 1,000 alerts/sec:
  Each write holds a connection for 150ms
  Need ~150 concurrent connections
  Constant cross-region network traffic

  WORKS at this volume but adds unnecessary latency.
  Every alert write takes 150ms instead of 2ms.
```

**Rejected because**: 150ms per write is unnecessary overhead when data is country-specific. Also doesn't scale if volume grows.

### Option B: RF=3 Local + Geo-Partitioning — Considered

Data is partitioned by country and pinned to the regional tservers. Raft consensus happens locally within the region.

```
Write: INSERT US alert → Raft among 3 US tservers → ~2ms
Cross-region read: EU reads US data → ~300ms round trip

At 1,000 alerts/sec:
  Write: ~2ms, ~1 concurrent connection
  All Raft traffic stays within the region

  SCALES WELL but cross-region reads are slow.
```

**Considered but not selected because**: Off-hours cross-region support at ~300ms is acceptable but not ideal. No region failure tolerance — if Americas DC goes down, US/CA/BR data is unavailable.

### Option C: RF=5 Local Majority + Geo-Partitioning — Selected

Data is partitioned by country. Each partition has 3 replicas in its home region (with leader preference) and 1 replica in each of the other 2 regions. Raft majority (3 of 5) is satisfied locally.

```
Write: INSERT US alert → Raft majority among 3 Americas tservers → ~2ms
       (2 remote replicas receive async, don't block commit)

Cross-region read: EU reads US data → follower replica in EU → ~2ms

At 1,000 alerts/sec:
  Write: ~2ms, ~1 concurrent connection per region
  Cross-region replication: ~2 MB/sec (async, background)
  Cross-region reads: ~2ms via local follower

  FAST EVERYWHERE. Survives region failure.
```

**Selected because**: Combines local write speed with fast cross-region reads. Region failure tolerance (2 copies survive elsewhere). Modest storage and bandwidth overhead is acceptable at this volume.

### Option D: RF=5 Across Regions (No Partitioning) — Rejected

5 copies of every write spread across regions without partitioning.

```
RF=5 across 3 regions:
  Replica distribution: US(2) + EU(2) + APAC(1)
  Majority = 3 of 5
  Leader(US) + 1 local(US) = 2 — NOT enough for majority
  Still need 1 cross-region ack → STILL ~150ms

  67% more storage than RF=3, same latency.
```

**Rejected because**: Same latency as Option A but 67% more storage. No benefit from the extra copies.

### Decision Summary

| | Write Latency | Cross-Region Read | At 1k/sec | Storage | Region Failure |
|---|---|---|---|---|---|
| **A: RF=3 cross-region** | ~150ms | ~2ms (follower) | 150 connections | 3x | Survives |
| **B: RF=3 local + partition** | ~2ms | ~300ms | 1 connection | 3x | Data lost |
| **C: RF=5 local + partition** | **~2ms** | **~2ms (follower)** | **1 connection** | **5x** | **Survives** |
| **D: RF=5 cross-region** | ~150ms | ~2ms (follower) | 150 connections | 5x | Survives |

---

## 4. How Replication Works

### Raft Consensus (The Core Mechanism)

YugabyteDB uses the Raft consensus protocol to replicate data. Every piece of data is stored in a **tablet** (a shard), and each tablet has a Raft group with a leader and followers.

With RF=5, each tablet has 5 replicas. Leader preference ensures the leader stays in the home region:

```
Tablet for alerts_us (US alerts):

  Americas (LEADER PREFERRED):
  TServer-1 (LEADER)      TServer-2 (FOLLOWER)     TServer-3 (FOLLOWER)
  ┌──────────────────┐    ┌──────────────────┐     ┌──────────────────┐
  │ WAL: LSN 1,2,3   │    │ WAL: LSN 1,2,3   │     │ WAL: LSN 1,2,3   │
  └──────────────────┘    └──────────────────┘     └──────────────────┘
         │                        ▲                         ▲
         │  Raft (local, ~0.5ms)  │                         │
         └────────────────────────┴─────────────────────────┘
         │
         │  Raft (cross-region, async after commit)
         ├──────────────────────────────────────────────────────────┐
         ▼                                                          ▼
  EU:                                     APAC:
  TServer-4 (FOLLOWER)                    TServer-7 (FOLLOWER)
  ┌──────────────────┐                    ┌──────────────────┐
  │ WAL: LSN 1,2,3   │                    │ WAL: LSN 1,2,3   │
  └──────────────────┘                    └──────────────────┘
  (receives writes ~60-150ms after commit) (receives writes ~80-150ms after commit)
```

### Write Path (Step by Step)

```
1. App sends: INSERT INTO alerts (country_code, alert_data)
              VALUES ('US', '{"source":"datadog","msg":"CPU high"}')

2. PostgreSQL partition routing:
   country_code = 'US' → alerts_us partition → americas_space tablespace

3. YB routes to the tablet leader for this row
   (leader is in Americas due to leader_preference)

4. Tablet Leader (TServer-1) appends to its WAL

5. Leader sends Raft AppendEntries to ALL followers:
   → TServer-2 (Americas): ack ~0.5ms  ← LOCAL
   → TServer-3 (Americas): ack ~0.5ms  ← LOCAL
   → TServer-4 (EU):       ack ~80ms   ← CROSS-REGION (doesn't block)
   → TServer-7 (APAC):     ack ~120ms  ← CROSS-REGION (doesn't block)

6. Majority reached (Leader + TServer-2 + TServer-3 = 3 of 5): COMMIT
   Total time: ~2ms

7. App gets: "INSERT 0 1" (success)

8. EU and APAC followers catch up in background (~80-150ms later)
   Already committed — doesn't affect the app.
```

### What Happens During Failures

```
Americas TServer-3 goes down:
  Local replicas: TServer-1 (Leader) + TServer-2
  Remote replicas: TServer-4 (EU) + TServer-7 (APAC)
  Majority = 3 of 5: Leader + TServer-2 + either remote = ✓
  Writes continue. Latency may increase to ~80ms if a remote
  ack is needed for majority. But this is a degraded state.

Americas TServer-1 (Leader) goes down:
  Leader election among remaining replicas (~3-5 seconds)
  TServer-2 or TServer-3 becomes new leader (leader preference)
  If both local followers are up, writes resume at ~2ms.

Entire Americas region goes down:
  EU (TServer-4) + APAC (TServer-7) = 2 of 5 — NOT a majority
  US/CA/BR WRITES STOP until Americas recovers.
  But: the data is safe (2 copies survive in EU + APAC).
  To restore writes: promote EU or APAC replica to leader manually.

  Note: reads from follower replicas in EU/APAC still work
  (serving data up to the point of failure).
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
- Make placement decisions for tablet replicas based on tablespace rules
- Route leader preference to the correct region

### What They Do NOT Do

**Placement flags do NOT control where data goes.** This is the most common misconception.

```
MISCONCEPTION:
  "I tagged my tserver as region=americas, so all Americas
   alerts will automatically go to this tserver."

  WRONG.

REALITY:
  Placement flags tell YB WHERE the tserver IS.
  TABLESPACES tell YB WHERE the data SHOULD GO.
  Without tablespaces, YB hash-distributes data
  RANDOMLY across ALL tservers in ALL regions.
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
```

### The Solution: Tablespaces + Partitions

Geo-partitioning creates a chain that links country codes to physical regions:

```
country_code → partition → tablespace → tservers (3 local + 2 remote)

'US' → alerts_us → americas_space → 3 Americas TServers (leader) + 1 EU + 1 APAC
'CA' → alerts_ca → americas_space → same physical placement
'BR' → alerts_br → americas_space → same physical placement
'DE' → alerts_de → eu_space       → 3 EU TServers (leader) + 1 Americas + 1 APAC
'JP' → alerts_jp → apac_space     → 3 APAC TServers (leader) + 1 Americas + 1 EU
```

### SQL Setup

#### Step 1: Create Tablespaces (RF=5, Leader Preference Per Region)

Each tablespace places 3 replicas in the home region (with `leader_preference`) and 1 replica in each of the other 2 regions:

```sql
-- Americas: 3 local (leader preferred) + 1 EU + 1 APAC
CREATE TABLESPACE americas_space WITH (
  replica_placement = '{"num_replicas":5, "placement_blocks":[
    {"cloud":"onprem","region":"americas","zone":"us-east-1","min_num_replicas":3,
     "leader_preference":1},
    {"cloud":"onprem","region":"eu","zone":"eu-west-1","min_num_replicas":1},
    {"cloud":"onprem","region":"apac","zone":"apac-tok-1","min_num_replicas":1}
  ]}'
);

-- EU: 3 local (leader preferred) + 1 Americas + 1 APAC
CREATE TABLESPACE eu_space WITH (
  replica_placement = '{"num_replicas":5, "placement_blocks":[
    {"cloud":"onprem","region":"eu","zone":"eu-west-1","min_num_replicas":3,
     "leader_preference":1},
    {"cloud":"onprem","region":"americas","zone":"us-east-1","min_num_replicas":1},
    {"cloud":"onprem","region":"apac","zone":"apac-tok-1","min_num_replicas":1}
  ]}'
);

-- APAC: 3 local (leader preferred) + 1 Americas + 1 EU
CREATE TABLESPACE apac_space WITH (
  replica_placement = '{"num_replicas":5, "placement_blocks":[
    {"cloud":"onprem","region":"apac","zone":"apac-tok-1","min_num_replicas":3,
     "leader_preference":1},
    {"cloud":"onprem","region":"americas","zone":"us-east-1","min_num_replicas":1},
    {"cloud":"onprem","region":"eu","zone":"eu-west-1","min_num_replicas":1}
  ]}'
);

-- Global tablespace: 1 replica per region (for tags, teams, etc.)
-- Writes are ~150ms (cross-region Raft) but these tables are small and rarely written
CREATE TABLESPACE global_space WITH (
  replica_placement = '{"num_replicas":3, "placement_blocks":[
    {"cloud":"onprem","region":"americas","zone":"us-east-1","min_num_replicas":1},
    {"cloud":"onprem","region":"eu","zone":"eu-west-1","min_num_replicas":1},
    {"cloud":"onprem","region":"apac","zone":"apac-tok-1","min_num_replicas":1}
  ]}'
);
```

#### Step 2: Create Tables

The schema has two categories: **global tables** (shared, no duplicates) and **geo-partitioned tables** (country-specific).

##### Global Tables (tags, teams, escalations)

```sql
-- Tags: global, no duplicates across countries
-- Writes are rare (admin operations) so ~150ms cross-region Raft is acceptable
-- Reads are ~2ms from any region (every region has a local replica)
CREATE TABLE tags (
  id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  name TEXT NOT NULL UNIQUE,
  description TEXT,
  created_at TIMESTAMPTZ DEFAULT now()
) TABLESPACE global_space;

-- Teams: global
CREATE TABLE teams (
  id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  name TEXT NOT NULL,
  created_at TIMESTAMPTZ DEFAULT now()
) TABLESPACE global_space;

-- Escalations: global (relates to tags and teams)
CREATE TABLE escalations (
  id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  tag_id UUID NOT NULL,       -- references tags(id) — enforced in app
  team_id UUID NOT NULL,      -- references teams(id) — enforced in app
  priority INT NOT NULL,
  notify_after_minutes INT,
  created_at TIMESTAMPTZ DEFAULT now()
) TABLESPACE global_space;
```

##### Geo-Partitioned Tables

```sql
-- Alerts: partitioned by country
CREATE TABLE alerts (
  id UUID DEFAULT gen_random_uuid(),
  country_code TEXT NOT NULL,
  name TEXT NOT NULL,
  severity TEXT NOT NULL DEFAULT 'info',
  status TEXT NOT NULL DEFAULT 'active',
  source TEXT,
  config JSONB,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  PRIMARY KEY (country_code, id)
) PARTITION BY LIST (country_code);

-- Alert-tag mapping: partitioned (co-located with alerts)
CREATE TABLE alert_tags (
  alert_id UUID NOT NULL,
  country_code TEXT NOT NULL,
  tag_id UUID NOT NULL,        -- references tags(id) — enforced in app
  PRIMARY KEY (country_code, alert_id, tag_id)
) PARTITION BY LIST (country_code);

-- Uptime windows: partitioned (belongs to alerts)
CREATE TABLE uptime_windows (
  id UUID DEFAULT gen_random_uuid(),
  alert_id UUID NOT NULL,
  country_code TEXT NOT NULL,
  day_of_week INT NOT NULL,
  start_time TIME NOT NULL,
  end_time TIME NOT NULL,
  PRIMARY KEY (country_code, id)
) PARTITION BY LIST (country_code);

-- Active alert instances: partitioned
CREATE TABLE active_alert_instances (
  id UUID DEFAULT gen_random_uuid(),
  alert_id UUID NOT NULL,
  country_code TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'firing',
  triggered_at TIMESTAMPTZ DEFAULT now(),
  resolved_at TIMESTAMPTZ,
  PRIMARY KEY (country_code, id)
) PARTITION BY LIST (country_code);

-- Comments: partitioned (belongs to active_alert_instances)
CREATE TABLE comments (
  id UUID DEFAULT gen_random_uuid(),
  instance_id UUID NOT NULL,
  country_code TEXT NOT NULL,
  author TEXT NOT NULL,
  body TEXT NOT NULL,
  created_at TIMESTAMPTZ DEFAULT now(),
  PRIMARY KEY (country_code, id)
) PARTITION BY LIST (country_code);

-- Downtimes: partitioned (belongs to active_alert_instances)
CREATE TABLE downtimes (
  id UUID DEFAULT gen_random_uuid(),
  instance_id UUID NOT NULL,
  country_code TEXT NOT NULL,
  reason TEXT,
  starts_at TIMESTAMPTZ NOT NULL,
  ends_at TIMESTAMPTZ,
  created_by TEXT NOT NULL,
  PRIMARY KEY (country_code, id)
) PARTITION BY LIST (country_code);
```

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

-- Repeat for ALL partitioned tables (alert_tags, uptime_windows,
-- active_alert_instances, comments, downtimes)
-- Each country gets a partition in each table, mapped to its region's tablespace.
```

### Result: Data Distribution Across Regions

```
Americas DC (3 tservers)         EU DC (3 tservers)        APAC DC (3 tservers)
┌──────────────────────┐        ┌────────────────────┐    ┌────────────────────┐
│                      │        │                    │    │                    │
│  alerts_us × 3 ★     │        │  alerts_us × 1     │    │  alerts_us × 1     │
│  alerts_ca × 3 ★     │        │  alerts_ca × 1     │    │  alerts_ca × 1     │
│  alerts_br × 3 ★     │        │  alerts_br × 1     │    │  alerts_br × 1     │
│  (leaders here)      │        │  (follower)        │    │  (follower)        │
│                      │        │                    │    │                    │
│  alerts_de × 1       │        │  alerts_de × 3 ★   │    │  alerts_de × 1     │
│  alerts_gb × 1       │        │  alerts_gb × 3 ★   │    │  alerts_gb × 1     │
│  alerts_fr × 1       │        │  alerts_fr × 3 ★   │    │  alerts_fr × 1     │
│  (follower)          │        │  (leaders here)    │    │  (follower)        │
│                      │        │                    │    │                    │
│  alerts_jp × 1       │        │  alerts_jp × 1     │    │  alerts_jp × 3 ★   │
│  alerts_au × 1       │        │  alerts_au × 1     │    │  alerts_au × 3 ★   │
│  alerts_sg × 1       │        │  alerts_sg × 1     │    │  alerts_sg × 3 ★   │
│  (follower)          │        │  (follower)        │    │  (leaders here)    │
│                      │        │                    │    │                    │
│  tags (global) × 1   │        │  tags (global) × 1 │    │  tags (global) × 1 │
│  teams (global) × 1  │        │  teams (global) × 1│    │  teams (global) × 1│
│                      │        │                    │    │                    │
└──────────────────────┘        └────────────────────┘    └────────────────────┘

★ = leader (via leader_preference)
```

---

## 7. Table Relationships and Foreign Keys

### Schema Relationships

```
                    GLOBAL (global_space)              GEO-PARTITIONED (per-region)
              ┌──────────────┐
              │    tags       │◄─────────┐
              └──────┬───────┘          │
                     │                   │
              ┌──────┴───────┐    ┌─────┴──────────┐
              │  escalations │    │    alerts       │──── uptime_windows
              └──────────────┘    │                 │──── alert_tags (→ tags)
              ┌──────────────┐    └───────┬────────┘
              │    teams     │            │
              └──────────────┘    ┌───────┴────────────────┐
                                  │  active_alert_instances │
                                  └───────┬────────────────┘
                                          │
                                  ┌───────┴───┬────────────┐
                                  │           │            │
                              comments    downtimes
```

### Why Foreign Keys Are Not Used

YugabyteDB (like PostgreSQL) does not support `FOREIGN KEY` constraints that reference partitioned tables. This means:

```sql
-- THIS FAILS:
CREATE TABLE comments (
  ...
  instance_id UUID REFERENCES active_alert_instances(id),  -- ERROR
  ...
) PARTITION BY LIST (country_code);
```

**What you lose**: The database won't automatically verify that a referenced row exists on INSERT, or cascade deletes.

**What you keep**: The `instance_id` column still exists. JOINs still work. The relationship is in the data model — only the automatic validation constraint is missing.

**Why it's acceptable for this system**:
- Related writes happen in the **same transaction, same region** (e.g., creating an alert instance and its first comment)
- The write path is controlled (ingestion pipeline and operator UI — not ad-hoc SQL)
- Deletes are rare (alerts resolve, they're rarely deleted)
- Worst case is an orphaned row (a comment pointing to a deleted instance), which is a minor data quality issue, not a system failure

**Mitigations**:
1. Wrap related writes in transactions (both tables are co-located, so transactions are local and fast)
2. Delete children before parents explicitly in application code
3. Protect tag deletion with an in-use check at the app layer
4. Run periodic cleanup jobs to remove orphaned rows

### How JOINs Work Between Global and Partitioned Tables

```sql
-- "Get all active alerts with their tags for US"
SELECT a.id, a.name, a.severity, t.name AS tag_name
FROM alerts a
JOIN alert_tags at ON a.id = at.alert_id AND a.country_code = at.country_code
JOIN tags t ON at.tag_id = t.id
WHERE a.country_code = 'US';

-- Execution:
--   alerts_us     → americas_space → Americas tservers (leader, local)  ~2ms
--   alert_tags_us → americas_space → Americas tservers (co-located)     ~2ms
--   tags          → global_space   → local replica in Americas          ~2ms
--   Total: ~2-5ms ✓
```

The `alert_tags` junction table is partitioned like alerts (co-located), and `tags` has a replica in every region (global). So this JOIN is fully local.

---

## 8. Multi-Country Per Region

### Country-to-Region Mapping

Each regional K8s cluster serves multiple countries. All countries in a region share the same tservers and tablespace.

| Region | K8s Cluster | Countries | Tablespace |
|--------|------------|-----------|------------|
| Americas | Americas K8s | US, CA, BR | `americas_space` |
| EU | EU K8s | DE, GB, FR | `eu_space` |
| APAC | APAC K8s | JP, AU, SG | `apac_space` |

### Within-Region Cross-Country Access

Countries in the same region access each other's data at local speed:

```
Canadian operator reads US alerts:
  SELECT * FROM alerts WHERE country_code = 'US';
  → alerts_us partition → americas_space → Americas tservers (leader here)
  → ~2ms ✓

Brazilian operator reads all Americas alerts:
  SELECT * FROM alerts WHERE country_code IN ('US', 'CA', 'BR');
  → All 3 partitions → all in americas_space → same tservers
  → ~2ms ✓
```

### Cross-Region Access

With RF=5 and follower reads enabled, cross-region reads are also fast:

```
EU operator reads US alerts (off-hours):
  SET yb_read_from_followers = true;
  SET yb_follower_read_staleness_ms = 5000;
  SELECT * FROM alerts WHERE country_code = 'US';
  → alerts_us has a follower replica in EU
  → Read from local follower: ~2ms ✓ (up to 5 seconds stale)

EU operator needs absolute latest US alert state:
  SET yb_read_from_followers = false;  -- strong read
  SELECT * FROM alerts WHERE country_code = 'US';
  → Must go to Americas leader: ~300ms (round trip)
```

---

## 9. Data Flow: Writes

### Local Write (Normal Operation — 90% of Traffic)

```
Alert hydration cycle — 30,000 alerts arrive from providers:

t=0ms    Ingestion pipeline (Americas): batch INSERT into alerts
         VALUES ('US', ...), ('US', ...), ('CA', ...), ('BR', ...) ...

t=0ms    PostgreSQL partition routing:
         country_code='US' → alerts_us → americas_space
         country_code='CA' → alerts_ca → americas_space
         country_code='BR' → alerts_br → americas_space

t=0ms    Each routed to tablet leader on Americas tservers
             │
             ├──→ Local followers (Americas): ack ~0.5ms
             │    3 of 5 majority reached: COMMIT (~2ms)
             │
             ├──→ EU follower: ack ~80ms (async, after commit)
             └──→ APAC follower: ack ~120ms (async, after commit)

Total write latency: ~2ms
EU/APAC followers catch up within ~150ms (background)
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
t=0ms    EU TServer-4: "Leader is in Americas. Forwarding."
             │
             ──── ~80ms network (EU → Americas) ────
             │
             ▼
t=80ms   Americas TServer-1 (leader): Raft consensus
             │
             ├──→ TServer-2 (Americas): ack ~0.5ms
             ├──→ TServer-3 (Americas): ack ~0.5ms → majority: COMMIT
             │
             ──── ~80ms network (Americas → EU) ────
             │
             ▼
t=161ms  App (EU) gets: "UPDATE 1"

Total: ~160ms. Acceptable for interactive off-hours operations.
```

---

## 10. Data Flow: Reads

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

### Cross-Region Read via Follower (Off-Hours)

```
EU operator reads US alerts with follower reads enabled:
  SET yb_read_from_followers = true;
  SELECT * FROM alerts WHERE country_code = 'US' AND status = 'active'
    │
    ▼
  alerts_us has a follower replica on EU TServer-4
    │
    ▼
  Read from local follower: ~2ms (data may be up to staleness window old)
```

### Read Latency vs Data Volume

Network round-trip dominates for cross-region strong reads, but data volume matters for large result sets:

```
Local reads (same region):
  50 rows (~50KB):       ~2ms
  10,000 rows (~10MB):   ~10-50ms (disk I/O + serialization)
  1M rows (~1GB):        seconds (full partition scan)

Cross-region strong reads:
  50 rows:   ~80ms (request) + 2ms (read) + ~80ms (response) = ~162ms
  10,000 rows: ~162ms + ~80ms (10MB transfer) = ~242ms
  1M rows:   ~162ms + ~8s (1GB transfer) = ~8s+

Cross-region follower reads:
  Any size: same as local reads (data is on local follower)
```

For the monitoring dashboard (50 rows, refreshes every 5 seconds), cross-region follower reads at ~2ms with 5-second staleness is ideal.

---

## 11. Performance at 1,000 Alerts/Sec

### Write Throughput Math

```
Burst pattern (hydration cycle):
  30,000 alerts arrive every 30 seconds
  Burst write rate: ~15,000 alerts/sec for ~2 seconds
  Then idle for ~28 seconds

Per region during burst (~5,000 alerts/sec):
  Write latency: ~2ms per insert
  Connections needed: 5,000 × 0.002s = 10 concurrent connections
  ysql_max_connections: 300 → 30x headroom

  With batch inserts (recommended):
    1 batch INSERT of 5,000 rows: ~50-200ms
    Connections needed: ~1

Sustained average (1,000 alerts/sec):
  Per region: ~333 alerts/sec
  Connections needed: 333 × 0.002s = ~1 concurrent connection
```

### Cross-Region Replication Bandwidth

```
1,000 alerts/sec × 1KB × 2 remote replicas = 2 MB/sec
  = ~5.2 TB/month cross-region traffic

On-prem: trivial for any dedicated inter-DC link
Cloud: ~$104/month (AWS cross-region at $0.02/GB)
```

### Storage Growth

```
30,000 alerts × every 30 seconds × 24 hours × 5 copies (RF=5):

  Per day:    30,000 × 2,880 cycles × 1KB × 5 = 432 GB/day
  Per month:  ~13 TB/month
  Per year:   ~156 TB/year

Retention strategy required:
  7 days:    ~3 TB active data
  30 days:   ~13 TB (size disks accordingly)
  90 days:   ~39 TB (consider archival to cold storage)
```

### Data Retention

YugabyteDB YSQL does not have built-in TTL. Use a periodic cleanup job:

```sql
-- Daily cleanup: delete resolved alerts older than 30 days
-- Run per country for partition pruning benefit
DELETE FROM alerts
WHERE country_code = 'US'
  AND status = 'resolved'
  AND created_at < now() - INTERVAL '30 days';
-- Repeat per country code
```

---

## 12. Where Configuration Lives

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
│  │  master_addresses:   │      │  tserver_replicas: 3     │     │
│  │   10.1.0.10:7100,    │      │                          │     │
│  │   10.2.0.10:7100,    │      │ eu/terraform.tfvars      │     │
│  │   10.3.0.10:7100     │      │  kube_context: k8s-eu    │     │
│  │                      │      │  master_replicas: 1      │     │
│  │ americas.yaml        │      │  tserver_replicas: 3     │     │
│  │  placement_region:   │      │                          │     │
│  │    americas           │      │ apac/terraform.tfvars    │     │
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
│  │ onprem.americas.    │      │   (RF=5, leader_pref)    │     │
│  │   us-east-1,        │      │                          │     │
│  │ onprem.eu.          │      │ CREATE TABLESPACE        │     │
│  │   eu-west-1,        │      │   global_space ...       │     │
│  │ onprem.apac.        │      │   (RF=3, 1 per region)   │     │
│  │   apac-tok-1        │      │                          │     │
│  │ 5                   │      │ CREATE TABLE alerts      │     │
│  │                     │      │   PARTITION BY LIST      │     │
│  │ (tells master the   │      │   (country_code)         │     │
│  │  cluster topology   │      │                          │     │
│  │  and RF=5)          │      │ CREATE TABLE tags        │     │
│  └─────────────────────┘      │   TABLESPACE global_space│     │
│                                └──────────────────────────┘     │
│                                                                 │
└─────────────────────────────────────────────────────────────────┘
```

### Deployment Order

```
1. Deploy Americas cluster:  terraform apply (in americas/ environment)
2. Deploy EU cluster:        terraform apply (in eu/ environment)
3. Deploy APAC cluster:      terraform apply (in apac/ environment)
4. Set cluster placement:    yb-admin modify_placement_info \
                               onprem.americas.us-east-1,\
                               onprem.eu.eu-west-1,\
                               onprem.apac.apac-tok-1 5
5. Create tablespaces:       SQL DDL (americas_space, eu_space, apac_space, global_space)
6. Create global tables:     tags, teams, escalations (in global_space)
7. Create partitioned tables: alerts, active_alert_instances, etc.
8. Create partitions:        per country, mapped to regional tablespaces
9. App connects and writes:  data automatically routes to correct region
```

---

## 13. Operational Procedures

### Adding a New Country to an Existing Region

When Mexico joins the Americas monitoring system:

```sql
-- One SQL statement per partitioned table. No infrastructure changes.
CREATE TABLE alerts_mx PARTITION OF alerts
  FOR VALUES IN ('MX') TABLESPACE americas_space;
CREATE TABLE alert_tags_mx PARTITION OF alert_tags
  FOR VALUES IN ('MX') TABLESPACE americas_space;
CREATE TABLE uptime_windows_mx PARTITION OF uptime_windows
  FOR VALUES IN ('MX') TABLESPACE americas_space;
CREATE TABLE active_alert_instances_mx PARTITION OF active_alert_instances
  FOR VALUES IN ('MX') TABLESPACE americas_space;
CREATE TABLE comments_mx PARTITION OF comments
  FOR VALUES IN ('MX') TABLESPACE americas_space;
CREATE TABLE downtimes_mx PARTITION OF downtimes
  FOR VALUES IN ('MX') TABLESPACE americas_space;
```

No Terraform changes. No Helm changes. No restarts. The app starts inserting with `country_code = 'MX'` and data routes automatically.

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
     5
6. Create new tablespace (RF=5 with leader preference in ME):
   CREATE TABLESPACE me_space WITH (
     replica_placement = '{"num_replicas":5, "placement_blocks":[
       {"cloud":"onprem","region":"me","zone":"me-central-1","min_num_replicas":3,
        "leader_preference":1},
       {"cloud":"onprem","region":"americas","zone":"us-east-1","min_num_replicas":1},
       {"cloud":"onprem","region":"eu","zone":"eu-west-1","min_num_replicas":1}
     ]}'
   );
   Note: With 4 regions, you choose which 2 remote regions get follower replicas
   (or increase RF to 7 for a copy in every region).
7. Create partitions for ME countries:
   CREATE TABLE alerts_ae PARTITION OF alerts FOR VALUES IN ('AE') TABLESPACE me_space;
   CREATE TABLE alerts_sa PARTITION OF alerts FOR VALUES IN ('SA') TABLESPACE me_space;
8. Update existing tablespaces if you want them to place a follower in ME.
```

---

## 14. Gotchas and Complexities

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

Every query that looks up by `id` must also include `country_code`:

```sql
-- SLOW (scans all partitions):
SELECT * FROM alerts WHERE id = 'some-uuid';

-- FAST (goes directly to the correct partition):
SELECT * FROM alerts WHERE country_code = 'US' AND id = 'some-uuid';
```

### 2. Foreign Keys Across Partitioned Tables Not Supported

See Section 7 for full details. The relationship exists in the data model — only the automatic database constraint is missing. Enforced in application code.

### 3. Partition Pruning Requires the Partition Key in the Query

```sql
-- GOOD: Partition pruning — only scans alerts_us
SELECT * FROM alerts WHERE country_code = 'US' AND status = 'active';

-- BAD: No partition pruning — scans ALL 9 partitions across ALL regions
SELECT * FROM alerts WHERE status = 'active';

-- CRITICAL: Design your application to always pass country_code in queries.
```

### 4. Cross-Region JOINs Are Slow (Without Follower Reads)

```sql
-- If escalations were NOT in global_space, this could cross regions:
SELECT a.*, e.priority
FROM alerts a
JOIN alert_tags at ON a.id = at.alert_id AND a.country_code = at.country_code
JOIN escalations e ON at.tag_id = e.tag_id
WHERE a.country_code = 'US';

-- Solution: escalations is in global_space (replica in every region)
-- so this JOIN is always local.
```

### 5. Follower Reads Require Staleness Tolerance

```sql
-- Follower reads are NOT enabled by default. Must opt-in per session:
SET yb_read_from_followers = true;
SET yb_follower_read_staleness_ms = 5000;  -- accept up to 5 seconds stale

-- Without these settings, cross-region reads go to the leader (~300ms)
-- With these settings, cross-region reads use local follower (~2ms, up to 5s stale)
```

For the monitoring dashboard (refreshes every 5 seconds), 5-second staleness is acceptable. For operations where the operator needs the absolute latest state (e.g., "was this alert just acknowledged?"), use strong reads.

### 6. Network Connectivity Between K8s Clusters

```
All tservers and masters must be able to reach each other directly.

Required ports:
  7100: Master RPC
  9100: TServer RPC

This requires:
  - VPN tunnel or dedicated link between datacenters
  - Routable pod IPs across clusters (or host-network mode)
  - Firewall rules allowing the above ports
  - NTP sync across all nodes (for hybrid logical clocks)
  - Max clock skew: default 500ms (configurable via --max_clock_skew_usec)
```

### 7. Schema Changes Must Account for Partitions

```sql
-- Adding a column to a partitioned table applies to ALL partitions:
ALTER TABLE alerts ADD COLUMN priority INTEGER DEFAULT 0;
-- Works — all partitions inherit the change.

-- GOTCHA: Always ALTER the parent table, never individual partitions directly.
```

### 8. Storage Growth with RF=5

RF=5 uses 67% more storage than RF=3. At 30,000 alerts per 30 seconds:

```
Per day:   432 GB
Per month: ~13 TB
Per year:  ~156 TB

A data retention strategy is essential. See Section 11.
```

### 9. Tablet Splitting Under Load

As data grows, YugabyteDB automatically splits tablets when they exceed a size threshold (default: 10 GB). Split tablets inherit the tablespace placement — they stay in the correct region. Be aware:

- Tablet splits cause brief pauses (~100ms) during the split operation
- More tablets = more Raft groups = more memory overhead per tserver (with RF=5, each tablet has 5 Raft group members)
- Monitor tablet count: `yb-admin list_tablets <table_name>`

### 10. Monitoring and Alerting (Meta)

Key YugabyteDB metrics to track:

```
Cluster health:
  - yb-admin list_all_tablet_servers (all 9 tservers healthy?)
  - yb-admin get_universe_config (RF=5 placement correct?)

Per-tserver:
  - Tablet count and leader count (leaders should match leader_preference)
  - RPC latency (p99) — watch for cross-region spikes
  - WAL write latency
  - RocksDB compaction pending bytes

Per-table:
  - Read/write latency (p50, p99)
  - Rows read/written per second
  - Tablet count per partition

Cluster-wide:
  - Cross-region RPC count (should be ~2x write rate for async replication)
  - Clock skew between regions
  - Under-replicated tablets (should be zero)
  - Follower lag (time behind leader) — affects follower read staleness
```

---

## 15. Latency Reference

All latency numbers are based on YugabyteDB published benchmarks for local operations and physics (speed of light in fiber) for cross-region hops. Actual numbers depend on hardware, network, and load.

| Operation | Estimated | Range | Source |
|---|---|---|---|
| Local read/write | ~2ms | 1-5ms p50, 5-20ms p99 | YB benchmarks (SSD, low load) |
| Cross-region one-way | ~80-150ms | 60-200ms | Physics + network overhead |
| Cross-region round-trip | ~160-300ms | 120-400ms | 2× one-way |
| Follower read (any region) | ~2ms | 1-5ms | Same as local (replica is local) |
| Global table write | ~150ms | 80-200ms | Cross-region Raft (RF=3 across regions) |
| Global table read | ~2ms | 1-5ms | Local replica in every region |

**Measure your actual latency** before committing to the architecture:

```bash
# Network latency between DCs
ping -c 100 <other-dc-ip>

# After deploying, measure actual query latency
ysqlsh -c "\timing" -c "INSERT INTO alerts (country_code, alert_data) VALUES ('US', '{\"test\":true}');"
```

---

## 16. Architecture Decision Summary

| | Option A | Option B | Option C (Selected) | Option D |
|---|---|---|---|---|
| | RF=3 cross-region | RF=3 local + partition | RF=5 local + partition | RF=5 cross-region |
| **Write latency** | ~150ms | ~2ms | **~2ms** | ~150ms |
| **Local read** | ~2ms (follower) | ~2ms | **~2ms** | ~2ms (follower) |
| **Cross-region read** | ~2ms (follower) | ~300ms | **~2ms (follower)** | ~2ms (follower) |
| **At 1k writes/sec** | 150 connections | 1 connection | **1 connection** | 150 connections |
| **Storage** | 3x | 3x | **5x** | 5x |
| **Cross-region bandwidth** | ~10 MB/sec constant | ~0 | **~2 MB/sec (async)** | ~10 MB/sec constant |
| **Survives region failure** | Yes | No | **Yes (data safe)** | Yes |
| **Off-hours support** | Fast | Slow (~300ms) | **Fast (~2ms follower)** | Fast |
| **Global tables** | N/A | N/A | **global_space (RF=3)** | N/A |

### Why Option C for the Monitoring System

1. **~2ms writes via local Raft majority** — 3 of 5 replicas are local, so writes never wait for cross-region acks
2. **~2ms cross-region reads via follower replicas** — every region has a copy of every partition, enabling fast off-hours dashboard access
3. **Region failure tolerance** — if Americas goes down, US/CA/BR data has copies in EU and APAC (reads continue, writes pause until recovery)
4. **Global tables for shared data** — tags, teams, escalations are replicated to all regions with no duplicates
5. **Scales with volume growth** — at 1,000 alerts/sec the system is lightly loaded; can handle 10-100x growth before needing more tservers
6. **Storage overhead is acceptable** — 5x vs 3x is 67% more storage, but disk is cheap compared to the operational benefit of fast reads everywhere and region failure tolerance
