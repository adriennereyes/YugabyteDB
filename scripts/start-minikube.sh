#!/usr/bin/env bash
set -euo pipefail

# start-minikube.sh
# Starts minikube with appropriate resources and enables the NGINX Ingress addon.
# Configurable via environment variables.

CPUS="${MINIKUBE_CPUS:-4}"
MEMORY="${MINIKUBE_MEMORY:-4096}"
DISK="${MINIKUBE_DISK:-40g}"
DRIVER="${MINIKUBE_DRIVER:-docker}"
K8S_VERSION="${MINIKUBE_K8S_VERSION:-v1.30.5}"

echo "=== Starting Minikube ==="
echo "CPUs:       ${CPUS} (override with MINIKUBE_CPUS)"
echo "Memory:     ${MEMORY}MB (override with MINIKUBE_MEMORY)"
echo "Disk:       ${DISK} (override with MINIKUBE_DISK)"
echo "Driver:     ${DRIVER} (override with MINIKUBE_DRIVER)"
echo "K8s:        ${K8S_VERSION} (override with MINIKUBE_K8S_VERSION)"
echo ""

# Start minikube if not already running
if minikube status &>/dev/null; then
  echo "[OK] Minikube is already running"
else
  echo "[STARTING] minikube..."
  minikube start \
    --cpus="${CPUS}" \
    --memory="${MEMORY}" \
    --disk-size="${DISK}" \
    --driver="${DRIVER}" \
    --kubernetes-version="${K8S_VERSION}"
  echo "[OK] Minikube started"
fi

# Enable NGINX Ingress addon
echo ""
echo "=== Enabling NGINX Ingress Addon ==="
minikube addons enable ingress

# Wait for Ingress Controller to be ready
echo ""
echo "Waiting for NGINX Ingress Controller to be ready..."
kubectl wait --namespace ingress-nginx \
  --for=condition=ready pod \
  --selector=app.kubernetes.io/component=controller \
  --timeout=120s

echo ""
echo "=== Minikube Ready ==="
echo "Cluster IP: $(minikube ip)"
echo "Dashboard:  minikube dashboard (optional)"
echo ""
echo "Next steps:"
echo "  make deploy-dev    # Deploy YugabyteDB to dev"
echo "  make deploy-prod   # Deploy YugabyteDB to prod"
