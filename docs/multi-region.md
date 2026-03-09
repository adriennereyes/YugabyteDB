# Multi-Region Deployment Guide

> **For the full geo-distributed architecture design** — including geo-partitioning, multi-country regions, data flow diagrams, performance analysis at 10k alerts/sec, and operational procedures — see [Geo-Distributed Architecture](geo-distributed-architecture.md).

This project currently deploys a single YugabyteDB cluster. This guide explains how to extend it for multi-region setups — either **geo-distributed** (one cluster spanning regions) or **xCluster** (separate clusters with replication).

## Which Approach to Choose

### Your Use Case: Global Monitoring System

Your system ingests alerts from external providers and serves operators across countries. Key requirements:
- High write throughput (alert ingestion)
- Fast reads (operators fetching alerts frequently)
- Alerts are mostly country-specific, but operators sometimes support other countries during off-hours

**Recommended: Geo-distributed** — one logical cluster spanning multiple regions with geo-partitioning to keep country-specific data local.

### Decision Matrix

| Factor | Geo-Distributed | xCluster |
|--------|----------------|----------|
| Consistency | Strong (synchronous Raft) | Eventual (async replication) |
| Write latency | Higher (cross-region consensus) | Lower (local writes only) |
| Data locality | Yes (geo-partitioning) | No (full copy each side) |
| Failover | Automatic (Raft) | Manual promotion |
| Complexity | Higher | Moderate |
| Cross-country alert visibility | Immediate | Delayed (seconds) |
| Race conditions on alert actioning | No | Possible |

## Option 1: Geo-Distributed Cluster

### Concept

One YugabyteDB cluster with tservers tagged by location. Data is synchronously replicated across regions via Raft consensus.

```
┌──────────────────────────────────────────────────────────┐
│              ONE YugabyteDB Cluster                       │
│                                                           │
│  ┌──────────────┐  ┌──────────────┐  ┌──────────────┐   │
│  │ K8s: US      │  │ K8s: EU      │  │ K8s: APAC    │   │
│  │ Master-1     │  │ Master-2     │  │ Master-3     │   │
│  │ TServer-1    │  │ TServer-2    │  │ TServer-3    │   │
│  │              │  │              │  │              │   │
│  │ placement:   │  │ placement:   │  │ placement:   │   │
│  │  region: us  │  │  region: eu  │  │  region: apac│   │
│  └──────────────┘  └──────────────┘  └──────────────┘   │
│                                                           │
│              Synchronous Raft Consensus                    │
└──────────────────────────────────────────────────────────┘
```

### Helm Values Changes

Add placement flags to each region's values file:

```yaml
# values-us.yaml
gflags:
  master:
    replication_factor: 3
    placement_cloud: onprem
    placement_region: us
    placement_zone: us-east-1
  tserver:
    placement_cloud: onprem
    placement_region: us
    placement_zone: us-east-1
```

```yaml
# values-eu.yaml
gflags:
  master:
    replication_factor: 3
    placement_cloud: onprem
    placement_region: eu
    placement_zone: eu-west-1
  tserver:
    placement_cloud: onprem
    placement_region: eu
    placement_zone: eu-west-1
```

### Terraform Changes

1. Add a `kube_context` variable to each environment so Terraform can target different clusters:

```hcl
# terraform/environments/us/terraform.tfvars
kube_context = "k8s-us-east"
environment  = "yugabyte-us"
```

```hcl
# terraform/environments/eu/terraform.tfvars
kube_context = "k8s-eu-west"
environment  = "yugabyte-eu"
```

2. After deploying all regions, configure the cluster placement:

```bash
# Set the cluster's placement policy
yb-admin -master_addresses master-1:7100,master-2:7100,master-3:7100 \
  modify_placement_info onprem.us.us-east-1,onprem.eu.eu-west-1,onprem.apac.apac-tok-1 3
```

### Geo-Partitioning (Data Locality)

To keep country-specific data in its region:

```sql
-- Create tablespace for each region
CREATE TABLESPACE us_tablespace WITH (
  replica_placement = '{"num_replicas": 3, "placement_blocks": [
    {"cloud": "onprem", "region": "us", "zone": "us-east-1", "min_num_replicas": 3}
  ]}'
);

-- Create table partitioned by country
CREATE TABLE alerts (
  id UUID DEFAULT gen_random_uuid(),
  country_code TEXT,
  alert_data JSONB,
  created_at TIMESTAMPTZ DEFAULT now()
) PARTITION BY LIST (country_code);

-- US alerts stay in US
CREATE TABLE alerts_us PARTITION OF alerts
  FOR VALUES IN ('US') TABLESPACE us_tablespace;

-- EU alerts stay in EU
CREATE TABLE alerts_eu PARTITION OF alerts
  FOR VALUES IN ('DE', 'FR', 'GB') TABLESPACE eu_tablespace;
```

### Simulating on Minikube

Use namespaces to simulate regions:

```yaml
# values-region-us.yaml (for namespace "yb-us")
gflags:
  tserver:
    placement_cloud: minikube
    placement_region: us
    placement_zone: us-1
```

Deploy to separate namespaces and configure placement via `yb-admin`.

## Option 2: xCluster Replication

### Concept

Two independent YugabyteDB clusters with asynchronous replication between them.

```
┌─────────────────────┐          ┌─────────────────────┐
│ Cluster A (Primary) │  async   │ Cluster B (Standby) │
│ K8s: US             │ ══════>  │ K8s: EU             │
│                     │          │                     │
│ Master-1, 2, 3      │          │ Master-1, 2, 3      │
│ TServer-1, 2, 3     │          │ TServer-1, 2, 3     │
└─────────────────────┘          └─────────────────────┘
```

### Setup Steps

1. Deploy two independent YugabyteDB clusters (one per region)
2. Create the same table schema on both clusters
3. Set up xCluster replication via `yb-admin`:

```bash
# On the source cluster, set up replication
yb-admin -master_addresses <source-masters> \
  setup_universe_replication \
  <replication-group-id> \
  <target-master-addresses> \
  <table-ids>
```

### Terraform Changes

1. Create separate environment directories for each cluster:

```
terraform/environments/
├── cluster-us/     # Primary cluster in US
└── cluster-eu/     # Standby cluster in EU
```

2. Each cluster has its own Terraform state and kubeconfig context
3. xCluster replication is configured via a post-deployment script (not Terraform)

### Bidirectional xCluster

For active-active replication (both clusters accept writes):

```bash
# Set up replication in both directions
yb-admin setup_universe_replication <id-a-to-b> <target-b-masters> <table-ids>
yb-admin setup_universe_replication <id-b-to-a> <target-a-masters> <table-ids>
```

**Warning**: Bidirectional xCluster can cause write conflicts. Use application-level conflict resolution.

## Migration Path

### From This Project to Geo-Distributed

1. Keep the existing Terraform module structure
2. Add `kube_context` per-environment (already supported via variable)
3. Add placement gflags to Helm values files
4. Deploy to each K8s cluster separately
5. Configure cluster placement via `yb-admin`
6. Set up geo-partitioned tables for data locality

### From This Project to xCluster

1. Keep the existing Terraform module structure
2. Deploy separate clusters to separate K8s clusters
3. Create a replication setup script
4. Configure replication via `yb-admin`

Both paths reuse the existing Terraform modules and Helm values — only configuration changes are needed.
