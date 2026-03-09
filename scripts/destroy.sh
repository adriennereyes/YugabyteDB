#!/usr/bin/env bash
set -euo pipefail

# destroy.sh — Teardown YugabyteDB from a specified environment
# Usage: ./scripts/destroy.sh <dev|prod>

ENVIRONMENT="${1:?Usage: ./scripts/destroy.sh <dev|prod>}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
TF_DIR="${PROJECT_ROOT}/terraform/environments/${ENVIRONMENT}"

# Validate environment name
if [[ ! "$ENVIRONMENT" =~ ^(dev|prod)$ ]]; then
  echo "Error: Environment must be 'dev' or 'prod'. Got: '${ENVIRONMENT}'"
  exit 1
fi

if [[ ! -d "$TF_DIR" ]]; then
  echo "Error: Terraform directory not found: ${TF_DIR}"
  exit 1
fi

echo "=== Destroying YugabyteDB in '${ENVIRONMENT}' ==="

cd "$TF_DIR"

# Check if there's state to destroy
if [[ ! -f "terraform.tfstate" ]]; then
  echo "No Terraform state found for '${ENVIRONMENT}'. Nothing to destroy."
  exit 0
fi

terraform init
terraform destroy -auto-approve

# Clean up PersistentVolumeClaims (YugabyteDB leaves these behind after helm uninstall)
echo ""
echo "Cleaning up PersistentVolumeClaims..."
kubectl delete pvc --all -n "$ENVIRONMENT" 2>/dev/null || echo "No PVCs to clean up"

echo ""
echo "=== Environment '${ENVIRONMENT}' destroyed ==="
