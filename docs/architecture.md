# Architecture

## Overview

This project uses four tools together to deploy YugabyteDB:

```
┌─────────────────────────────────────────────────────────┐
│                    GitHub Actions                        │
│  CI only: lint YAML, validate Terraform, template Helm   │
└──────────────────────┬──────────────────────────────────┘
                       │ validates
                       ▼
┌─────────────────────────────────────────────────────────┐
│                     Terraform                            │
│  Composes 3 modules: namespace → yugabyte → ingress      │
│  Each environment (dev/prod) has its own state            │
└──────────────────────┬──────────────────────────────────┘
                       │ drives
                       ▼
┌─────────────────────────────────────────────────────────┐
│                       Helm                               │
│  Official YugabyteDB chart + common/env-specific values  │
│  Deploys StatefulSets, Services, ConfigMaps              │
└──────────────────────┬──────────────────────────────────┘
                       │ deploys to
                       ▼
┌─────────────────────────────────────────────────────────┐
│                   Kubernetes (minikube)                   │
│  ┌─────────┐  ┌──────────────┐  ┌──────────────┐       │
│  │ ingress │  │   dev ns     │  │   prod ns    │       │
│  │ -nginx  │  │ YB master(s) │  │ YB master(s) │       │
│  │         │  │ YB tserver(s)│  │ YB tserver(s)│       │
│  └─────────┘  └──────────────┘  └──────────────┘       │
└─────────────────────────────────────────────────────────┘
```

## Component Responsibilities

### Terraform
- **What it does**: Orchestrates the deployment. Creates namespaces, installs the Helm chart, configures Ingress.
- **What it doesn't do**: Doesn't provision the Kubernetes cluster itself (that's minikube's job).
- **State**: Each environment has its own local `terraform.tfstate` file. No shared state.

### Helm
- **What it does**: Manages the YugabyteDB application lifecycle (install, upgrade, rollback).
- **Chart**: Official `yugabyte/yugabyte` from `https://charts.yugabyte.com`
- **Values layering**: `common.yaml` (shared) + `<env>.yaml` (overrides) = final configuration.

### NGINX Ingress Controller
- **What it does**: Routes external traffic to YugabyteDB services inside the cluster.
- **HTTP routing**: Ingress resources route `yb-dev.local` / `yb-prod.local` to the Master UI.
- **TCP routing**: ConfigMap-based port mapping for YSQL (5433) and YCQL (9042).

### GitHub Actions
- **What it does**: Validates that all configuration files are correct on every push/PR.
- **What it doesn't do**: Does not deploy. Deployment is local only (via scripts).

## Terraform Module Structure

```
terraform/
├── versions.tf            # Provider config (shared reference, not used directly)
├── modules/
│   ├── namespace/          # Input: environment name → Output: namespace name
│   ├── yugabyte/           # Input: namespace, chart version, replicas → Output: service names
│   └── ingress/            # Input: namespace, ports → Output: hostnames, ports
└── environments/
    ├── dev/                # Root config: wires modules together with dev values
    └── prod/               # Root config: wires modules together with prod values
```

Each environment directory is a complete Terraform root module. It:
1. Declares providers (kubernetes, helm) pointing at the minikube kubeconfig
2. Calls the three modules in dependency order
3. Has its own `terraform.tfvars` with environment-specific values
4. Maintains its own state file

## Design Decisions

### Why Terraform wraps Helm (not standalone Helm)
- Terraform manages the namespace, Helm release, and Ingress as a single unit
- `terraform destroy` cleans up everything, not just the Helm release
- Terraform's state tracks what was deployed, enabling drift detection
- At work, Terraform likely manages other infrastructure alongside YugabyteDB

### Why separate directories (not Terraform workspaces)
- Each environment has physically separate state files
- Different `terraform.tfvars` per environment (not just variable overrides)
- Reduces the risk of accidentally applying dev config to prod
- Easier to understand for operators who aren't Terraform experts

### Why `enableLoadBalancer: false`
- On-prem Kubernetes clusters typically don't have cloud load balancer integration
- ClusterIP services with NGINX Ingress is the standard on-prem pattern
- On minikube, LoadBalancer services require `minikube tunnel` to work

### Why production gflags in common.yaml
- Gflags like `ysql_max_connections=300` and `enable_deadlock_detection=true` should be the default
- Environment-specific values (replica count, resources) go in `dev.yaml` / `prod.yaml`
- This ensures dev and prod use the same database behavior, only differing in scale
