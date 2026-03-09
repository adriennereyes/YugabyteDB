#!/usr/bin/env bash
set -euo pipefail

# setup-prerequisites.sh
# Installs minikube, Helm, and Terraform on macOS via Homebrew.
# Idempotent — skips tools that are already installed.

echo "=== YugabyteDB Project: Prerequisites Setup ==="
echo ""

# Check for Homebrew
if ! command -v brew &>/dev/null; then
  echo "Error: Homebrew is not installed."
  echo "Install it from https://brew.sh"
  exit 1
fi

install_if_missing() {
  local tool="$1"
  local brew_package="${2:-$1}"

  if command -v "$tool" &>/dev/null; then
    echo "[OK] $tool is already installed: $(command -v "$tool")"
  else
    echo "[INSTALLING] $tool..."
    brew install "$brew_package"
    echo "[OK] $tool installed successfully"
  fi
}

# Install required tools
install_if_missing "minikube" "minikube"
install_if_missing "kubectl" "kubernetes-cli"
install_if_missing "helm" "helm"
install_if_missing "terraform" "hashicorp/tap/terraform"

echo ""
echo "=== Version Check ==="
echo "minikube:  $(minikube version --short 2>/dev/null || echo 'not found')"
echo "kubectl:   $(kubectl version --client --short 2>/dev/null || kubectl version --client 2>/dev/null | head -1)"
echo "helm:      $(helm version --short 2>/dev/null || echo 'not found')"
echo "terraform: $(terraform version -json 2>/dev/null | python3 -c "import sys,json; print(json.load(sys.stdin)['terraform_version'])" 2>/dev/null || terraform version 2>/dev/null | head -1)"
echo ""
echo "=== Docker Check ==="
if command -v docker &>/dev/null; then
  echo "[OK] Docker is installed: $(docker --version)"
  if docker info &>/dev/null; then
    echo "[OK] Docker daemon is running"
  else
    echo "[WARNING] Docker is installed but the daemon is not running."
    echo "Start Docker Desktop or the Docker daemon before running minikube."
  fi
else
  echo "[ERROR] Docker is not installed. minikube requires Docker (or another driver)."
  echo "Install Docker Desktop from https://www.docker.com/products/docker-desktop/"
  exit 1
fi

echo ""
echo "All prerequisites installed. Next step: ./scripts/start-minikube.sh"
