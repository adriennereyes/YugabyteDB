# Getting Started

Step-by-step guide to deploy YugabyteDB on minikube from scratch.

## Prerequisites

- macOS with Homebrew installed
- Docker Desktop installed and running
- At least 8 GB RAM (4 GB allocated to minikube)

## Step 1: Install Tools

```bash
./scripts/setup-prerequisites.sh
```

This installs (via Homebrew):
- **minikube** — local Kubernetes cluster
- **kubectl** — Kubernetes CLI
- **helm** — Kubernetes package manager
- **terraform** — Infrastructure as Code

## Step 2: Start Minikube

```bash
./scripts/start-minikube.sh
```

This starts minikube with:
- 4 CPUs, 4 GB RAM (configurable via `MINIKUBE_CPUS`, `MINIKUBE_MEMORY`)
- Docker driver
- NGINX Ingress addon enabled

### Customize Resources

```bash
MINIKUBE_CPUS=6 MINIKUBE_MEMORY=8192 ./scripts/start-minikube.sh
```

## Step 3: Deploy YugabyteDB

### Dev Environment (single-node)

```bash
make deploy-dev
```

Deploys 1 YB-Master + 1 YB-TServer with replication factor 1. Uses minimal resources (0.3 CPU / 0.3 Gi per pod).

### Prod Environment (3-node HA)

```bash
make deploy-prod
```

Deploys 3 YB-Masters + 3 YB-TServers with replication factor 3. **Destroy dev first** on 8 GB machines:

```bash
make destroy-dev
make deploy-prod
```

## Step 4: Verify Deployment

```bash
make status
```

Expected output for dev:
```
--- Environment: dev ---
  Pods:
    yb-master-0     1/1     Running
    yb-tserver-0    1/1     Running
```

Wait for all pods to show `Running` status. This may take 2-5 minutes.

## Step 5: Connect to YugabyteDB

### YSQL (PostgreSQL-compatible)

```bash
make connect-dev-ysql
# In another terminal:
psql -h 127.0.0.1 -p 5433 -U yugabyte
```

### Master Web UI

```bash
make connect-dev-ui
# Open browser: http://127.0.0.1:7000
```

### YCQL (Cassandra-compatible)

```bash
make connect-dev-ycql
# In another terminal:
ycqlsh 127.0.0.1 9042
```

## Step 6: Teardown

```bash
make destroy-dev    # Destroy dev environment
make destroy-prod   # Destroy prod environment
minikube stop       # Stop minikube (preserves state)
minikube delete     # Delete minikube entirely
```

## Quick Reference

| Command | Description |
|---------|-------------|
| `make setup` | Install prerequisites |
| `make start` | Start minikube |
| `make deploy-dev` | Deploy dev (RF=1) |
| `make deploy-prod` | Deploy prod (RF=3) |
| `make status` | Show all environments |
| `make connect-dev-ysql` | Connect to dev YSQL |
| `make connect-dev-ui` | Open dev Master UI |
| `make destroy-dev` | Destroy dev |
| `make destroy-prod` | Destroy prod |
| `make help` | List all commands |
