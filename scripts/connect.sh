#!/usr/bin/env bash
set -euo pipefail

# connect.sh — Port-forward to YugabyteDB services for local access
# Usage: ./scripts/connect.sh <dev|prod> [ysql|ycql|ui]

ENVIRONMENT="${1:?Usage: ./scripts/connect.sh <dev|prod> [ysql|ycql|ui]}"
SERVICE="${2:-ysql}"

# Validate environment name
if [[ ! "$ENVIRONMENT" =~ ^(dev|prod)$ ]]; then
  echo "Error: Environment must be 'dev' or 'prod'. Got: '${ENVIRONMENT}'"
  exit 1
fi

# Check if namespace exists
if ! kubectl get namespace "$ENVIRONMENT" &>/dev/null; then
  echo "Error: Environment '${ENVIRONMENT}' is not deployed."
  echo "Deploy it with: make deploy-${ENVIRONMENT}"
  exit 1
fi

case "$SERVICE" in
  ysql)
    echo "=== Port-forwarding YSQL for '${ENVIRONMENT}' ==="
    echo "Connect with: ysqlsh -h 127.0.0.1 -p 5433"
    echo "  or: psql -h 127.0.0.1 -p 5433 -U yugabyte"
    echo "Press Ctrl+C to stop."
    echo ""
    kubectl port-forward -n "$ENVIRONMENT" svc/yb-tserver-service 5433:5433
    ;;
  ycql)
    echo "=== Port-forwarding YCQL for '${ENVIRONMENT}' ==="
    echo "Connect with: ycqlsh 127.0.0.1 9042"
    echo "Press Ctrl+C to stop."
    echo ""
    kubectl port-forward -n "$ENVIRONMENT" svc/yb-tserver-service 9042:9042
    ;;
  ui)
    echo "=== Port-forwarding Master UI for '${ENVIRONMENT}' ==="
    echo "Open in browser: http://127.0.0.1:7000"
    echo "Press Ctrl+C to stop."
    echo ""
    kubectl port-forward -n "$ENVIRONMENT" svc/yb-master-ui 7000:7000
    ;;
  *)
    echo "Error: Unknown service '${SERVICE}'. Use 'ysql', 'ycql', or 'ui'."
    exit 1
    ;;
esac
