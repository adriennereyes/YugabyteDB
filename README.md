# YugabyteDB Kubernetes Deployment

Automated deployment of YugabyteDB OSS on Kubernetes using Terraform, Helm, and NGINX Ingress Controller. Designed for local development on minikube with patterns that transfer directly to on-prem production clusters.

## What This Project Does

- Deploys YugabyteDB OSS to Kubernetes namespaces (dev / prod)
- Uses Terraform modules to manage the full lifecycle (namespace, Helm release, Ingress)
- Configures NGINX Ingress Controller for HTTP (Master UI) and TCP (YSQL/YCQL) access
- Includes production-grade gflags tuned for high-throughput workloads
- Provides deployment scripts and a Makefile for one-command operations
- Validates everything via GitHub Actions CI

## Quick Start

### 1. Install Prerequisites

```bash
./scripts/setup-prerequisites.sh
```

Installs minikube, Helm, and Terraform via Homebrew.

### 2. Start Minikube

```bash
./scripts/start-minikube.sh
```

Starts minikube with 4 CPUs / 4GB RAM and enables the NGINX Ingress addon.

### 3. Deploy

```bash
make deploy-dev    # Single-node YugabyteDB (RF=1)
make deploy-prod   # 3-node HA YugabyteDB (RF=3)
```

### 4. Connect

```bash
make connect-dev-ysql   # Port-forward YSQL (PostgreSQL-compatible) on port 5433
make connect-dev-ui     # Port-forward Master UI on port 7000
```

### 5. Teardown

```bash
make destroy-dev
make destroy-prod
```

## Architecture

```
minikube cluster
├── ingress-nginx namespace (NGINX Ingress Controller)
│   └── tcp-services ConfigMap (YSQL/YCQL port mapping)
├── dev namespace
│   ├── YugabyteDB (1 master + 1 tserver)
│   └── Ingress: yb-dev.local -> Master UI
└── prod namespace
    ├── YugabyteDB (3 masters + 3 tservers)
    └── Ingress: yb-prod.local -> Master UI
```

## Port Mapping

| Environment | YSQL Port | YCQL Port | Master UI |
|-------------|-----------|-----------|-----------|
| dev         | 5433      | 9042      | yb-dev.local (port 80) |
| prod        | 25433     | 29042     | yb-prod.local (port 80) |

## Deployment Modes

The setup is configurable between single-node and HA:

| Mode | Replicas | Replication Factor | Use Case |
|------|----------|--------------------|----------|
| Single-node | 1 master + 1 tserver | RF=1 | Development, testing |
| HA Cluster | 3 masters + 3 tservers | RF=3 | Production, staging |

Switch modes by changing `replicas` and `replication_factor` in the environment's Helm values file.

## Resource Requirements

| Environment | minikube CPUs | minikube RAM | Notes |
|-------------|---------------|--------------|-------|
| dev         | 4             | 4 GB         | Fits on 8GB machine |
| prod        | 4             | 4 GB         | Tight on 8GB; run alone |

**Important**: Only run one environment at a time on machines with 8GB RAM.

## Documentation

- [Getting Started](docs/getting-started.md) - Detailed quickstart guide
- [Architecture](docs/architecture.md) - Design decisions and component overview
- [Environments](docs/environments.md) - Namespace strategy and configuration
- [Ingress](docs/ingress.md) - NGINX Ingress setup for HTTP and TCP
- [Multi-Region](docs/multi-region.md) - Extending to geo-distributed or xCluster
- [Geo-Distributed Architecture](docs/geo-distributed-architecture.md) - Full architecture design for the global monitoring system
- [Troubleshooting](docs/troubleshooting.md) - Common issues and fixes

## Tech Stack

- **YugabyteDB OSS** - Distributed SQL database
- **Kubernetes / minikube** - Container orchestration
- **Terraform** - Infrastructure as Code (Helm + Kubernetes providers)
- **Helm** - Kubernetes package manager
- **NGINX Ingress Controller** - Traffic routing
- **GitHub Actions** - CI validation
