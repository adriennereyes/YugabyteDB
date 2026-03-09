# Environments

## Strategy

Each environment is a Kubernetes namespace with its own:
- Terraform state file (independent lifecycle)
- Helm release (independent YugabyteDB installation)
- Ingress resources (independent routing)
- PersistentVolumeClaims (independent storage)

```
minikube cluster
├── ingress-nginx     (shared NGINX Ingress Controller)
├── dev               (namespace: single-node YugabyteDB)
└── prod              (namespace: 3-node HA YugabyteDB)
```

## Environment Comparison

| Aspect | Dev | Prod |
|--------|-----|------|
| Namespace | `dev` | `prod` |
| Masters | 1 | 3 |
| TServers | 1 | 3 |
| Replication Factor | 1 | 3 |
| CPU per pod | 0.3 (request) / 0.5 (limit) | 0.5 (request) / 1.0 (limit) |
| Memory per pod | 0.3Gi (request) / 0.5Gi (limit) | 0.5Gi (request) / 1.0Gi (limit) |
| Storage (master) | 2 Gi | 5 Gi |
| Storage (tserver) | 2 Gi | 10 Gi |
| YSQL port | 5433 | 25433 |
| YCQL port | 9042 | 29042 |
| UI hostname | yb-dev.local | yb-prod.local |

## Resource Requirements

With 8 GB RAM on the host machine:

| Scenario | Feasibility |
|----------|-------------|
| Dev alone | Works (2 pods, ~0.6 CPU / 0.6Gi) |
| Prod alone | Tight (6 pods, ~3.0 CPU / 3.0Gi) |
| Dev + Prod | Does not fit — destroy one before deploying the other |

### Increasing Resources

If your machine has more RAM, increase minikube allocation:

```bash
MINIKUBE_CPUS=8 MINIKUBE_MEMORY=12288 ./scripts/start-minikube.sh
```

Then update `helm/values/prod.yaml` to use more resources per pod.

## Changing Deployment Mode

To switch dev from single-node to HA (or vice versa), edit two files:

### 1. Helm values (`helm/values/dev.yaml`)

```yaml
# Change from single-node:
replicas:
  master: 3      # was 1
  tserver: 3     # was 1
  totalMasters: 3  # was 1

gflags:
  master:
    replication_factor: 3  # was 1
```

### 2. Terraform variables (`terraform/environments/dev/terraform.tfvars`)

```hcl
master_replicas  = 3  # was 1
tserver_replicas = 3  # was 1
```

Then redeploy:

```bash
make deploy-dev
```

## Adding a New Environment

To add a `staging` environment:

1. Create `helm/values/staging.yaml` (copy from `dev.yaml` or `prod.yaml`, adjust)
2. Create `terraform/environments/staging/` (copy from `dev/`, update `terraform.tfvars`)
3. Set unique TCP ports in `terraform.tfvars` (e.g., `ysql_external_port = 15433`)
4. Update `scripts/deploy.sh` and `scripts/destroy.sh` to accept "staging"
5. Add `staging` to the CI matrix in `.github/workflows/ci.yaml`
6. Add Makefile targets (`deploy-staging`, `destroy-staging`, etc.)

## Terraform State

Each environment maintains its own state:

```
terraform/environments/dev/terraform.tfstate    # Dev state
terraform/environments/prod/terraform.tfstate   # Prod state
```

State files are git-ignored. Destroying one environment does not affect the other.

To switch to remote state (e.g., S3, GCS), change `backend.tf` in each environment directory.
