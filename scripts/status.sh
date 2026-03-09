#!/usr/bin/env bash
set -euo pipefail

# status.sh — Show status of YugabyteDB across all environments
# Usage: ./scripts/status.sh

ENVIRONMENTS=("dev" "prod")

echo "=== YugabyteDB Deployment Status ==="
echo ""

# Check minikube
if minikube status &>/dev/null; then
  echo "Minikube: RUNNING (IP: $(minikube ip))"
else
  echo "Minikube: NOT RUNNING"
  echo "Start it with: ./scripts/start-minikube.sh"
  exit 0
fi

echo ""

for env in "${ENVIRONMENTS[@]}"; do
  echo "--- Environment: ${env} ---"

  # Check if namespace exists
  if ! kubectl get namespace "$env" &>/dev/null; then
    echo "  Status: NOT DEPLOYED"
    echo ""
    continue
  fi

  echo "  Pods:"
  kubectl get pods -n "$env" --no-headers 2>/dev/null | sed 's/^/    /' || echo "    None"
  echo ""

  echo "  Services:"
  kubectl get svc -n "$env" --no-headers 2>/dev/null | sed 's/^/    /' || echo "    None"
  echo ""

  echo "  Ingress:"
  kubectl get ingress -n "$env" --no-headers 2>/dev/null | sed 's/^/    /' || echo "    None"
  echo ""

  echo "  PVCs:"
  kubectl get pvc -n "$env" --no-headers 2>/dev/null | sed 's/^/    /' || echo "    None"
  echo ""
done

echo "=== NGINX Ingress Controller ==="
kubectl get pods -n ingress-nginx -l app.kubernetes.io/component=controller --no-headers 2>/dev/null | sed 's/^/  /' || echo "  Not found"
echo ""

echo "=== TCP Services ConfigMap ==="
for env in "${ENVIRONMENTS[@]}"; do
  if kubectl get configmap "tcp-services-${env}" -n ingress-nginx &>/dev/null; then
    echo "  ${env}:"
    kubectl get configmap "tcp-services-${env}" -n ingress-nginx -o jsonpath='{.data}' 2>/dev/null | sed 's/^/    /'
    echo ""
  fi
done
