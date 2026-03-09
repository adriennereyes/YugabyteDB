#!/usr/bin/env bash
set -euo pipefail

# deploy.sh — Deploy YugabyteDB to a specified environment
# Usage: ./scripts/deploy.sh <dev|prod>

ENVIRONMENT="${1:?Usage: ./scripts/deploy.sh <dev|prod>}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
TF_DIR="${PROJECT_ROOT}/terraform/environments/${ENVIRONMENT}"

# Validate environment name
if [[ ! "$ENVIRONMENT" =~ ^(dev|prod)$ ]]; then
  echo "Error: Environment must be 'dev' or 'prod'. Got: '${ENVIRONMENT}'"
  exit 1
fi

# Check that the Terraform directory exists
if [[ ! -d "$TF_DIR" ]]; then
  echo "Error: Terraform directory not found: ${TF_DIR}"
  exit 1
fi

# Verify minikube is running
if ! minikube status &>/dev/null; then
  echo "Error: minikube is not running."
  echo "Start it with: ./scripts/start-minikube.sh"
  exit 1
fi

# Verify NGINX Ingress Controller is running
if ! kubectl get pods -n ingress-nginx -l app.kubernetes.io/component=controller --field-selector=status.phase=Running 2>/dev/null | grep -q "controller"; then
  echo "Warning: NGINX Ingress Controller may not be ready."
  echo "Enable it with: minikube addons enable ingress"
fi

# Add Helm repo (idempotent)
echo "=== Adding YugabyteDB Helm Repository ==="
helm repo add yugabytedb https://charts.yugabyte.com 2>/dev/null || true
helm repo update

# Run Terraform
echo ""
echo "=== Deploying YugabyteDB to '${ENVIRONMENT}' ==="
cd "$TF_DIR"

echo "Initializing Terraform..."
terraform init

echo ""
echo "Planning deployment..."
terraform plan -out=tfplan

echo ""
echo "Applying deployment..."
terraform apply tfplan

# Clean up plan file
rm -f tfplan

# Show deployment status
echo ""
echo "=== Deployment Complete ==="
echo ""
echo "--- Pods ---"
kubectl get pods -n "$ENVIRONMENT" -o wide 2>/dev/null || echo "No pods found"
echo ""
echo "--- Services ---"
kubectl get svc -n "$ENVIRONMENT" 2>/dev/null || echo "No services found"
echo ""
echo "--- Ingress ---"
kubectl get ingress -n "$ENVIRONMENT" 2>/dev/null || echo "No ingress found"
echo ""
echo "=== Access YugabyteDB ==="
echo "Master UI:  ./scripts/connect.sh ${ENVIRONMENT} ui"
echo "YSQL:       ./scripts/connect.sh ${ENVIRONMENT} ysql"
echo "YCQL:       ./scripts/connect.sh ${ENVIRONMENT} ycql"
