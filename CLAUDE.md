# YugabyteDB Deployment Project

## Project Overview
Automated YugabyteDB OSS deployment on Kubernetes using Helm, Terraform, GitHub Actions, and minikube. Designed to mirror on-prem K8s deployments with NGINX Ingress Controller.

## Architecture
- **Environments**: dev (1 replica, RF=1) and prod (3 replicas, RF=3), deployed to separate K8s namespaces
- **Terraform**: Modular structure with namespace, yugabyte, and ingress modules. Each environment has its own directory and state.
- **Helm**: Official YugabyteDB chart from https://charts.yugabyte.com. Common values + per-environment overrides.
- **Ingress**: NGINX Ingress Controller. HTTP Ingress for Master UI, TCP ConfigMap for YSQL/YCQL ports.
- **CI**: GitHub Actions for validation only (lint, validate, template). Deployment is local via scripts.

## Conventions
- Terraform files use 2-space indentation
- YAML files use 2-space indentation
- Shell scripts use `set -euo pipefail` and pass shellcheck
- All scripts accept environment as first argument: `./scripts/deploy.sh dev`
- Environment names are strictly `dev` or `prod`

## Key Paths
- `terraform/modules/` — reusable Terraform modules
- `terraform/environments/` — per-environment root configs
- `helm/values/` — Helm values files (common + per-env)
- `scripts/` — operational scripts (deploy, destroy, status, connect)
- `docs/` — project documentation

## Important Notes
- `enableLoadBalancer` is set to `false` — we use ClusterIP + Ingress (matches on-prem)
- `preflight.skipAll` is `true` — YugabyteDB preflight checks fail on minikube
- TCP services (YSQL 5433, YCQL 9042) use NGINX tcp-services ConfigMap, not HTTP Ingress
- Dev uses ports 5433/9042, prod uses 25433/29042
- Only run one environment at a time on this machine (8GB RAM constraint)
