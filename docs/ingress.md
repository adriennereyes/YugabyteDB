# NGINX Ingress Configuration

## Overview

YugabyteDB exposes three types of endpoints, each requiring different Ingress handling:

| Service | Port | Protocol | Ingress Method |
|---------|------|----------|----------------|
| Master Web UI | 7000 | HTTP | Standard Kubernetes Ingress resource |
| YSQL (PostgreSQL-compatible) | 5433 | TCP | NGINX `tcp-services` ConfigMap |
| YCQL (Cassandra-compatible) | 9042 | TCP | NGINX `tcp-services` ConfigMap |

## How It Works

### HTTP Routing (Master UI)

Standard Kubernetes Ingress resources route HTTP traffic based on hostname:

```
Browser → yb-dev.local:80 → NGINX Ingress → yb-master-ui:7000 (dev namespace)
Browser → yb-prod.local:80 → NGINX Ingress → yb-master-ui:7000 (prod namespace)
```

The Ingress resource is created by the `terraform/modules/ingress/` module:

```yaml
# Rendered Ingress resource (simplified)
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: yugabyte-ui
  namespace: dev
spec:
  ingressClassName: nginx
  rules:
    - host: yb-dev.local
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: yb-master-ui
                port:
                  number: 7000
```

### TCP Routing (YSQL / YCQL)

YSQL and YCQL use TCP protocols (not HTTP), so standard Ingress resources can't route them. NGINX Ingress Controller supports TCP routing via a ConfigMap.

```
psql → minikube-ip:5433 → NGINX Ingress (TCP) → yb-tserver-service:5433 (dev namespace)
psql → minikube-ip:25433 → NGINX Ingress (TCP) → yb-tserver-service:5433 (prod namespace)
```

The TCP ConfigMap maps external ports to internal services:

```yaml
# tcp-services ConfigMap (created by Terraform)
apiVersion: v1
kind: ConfigMap
metadata:
  name: tcp-services-dev
  namespace: ingress-nginx
data:
  "5433": "dev/yb-tserver-service:5433"    # YSQL
  "9042": "dev/yb-tserver-service:9042"    # YCQL
```

### Port Mapping

Each environment uses unique external ports to avoid conflicts:

| Environment | YSQL | YCQL | Master UI |
|-------------|------|------|-----------|
| dev | 5433 | 9042 | yb-dev.local:80 |
| prod | 25433 | 29042 | yb-prod.local:80 |

## Local Access Setup

### Option 1: kubectl port-forward (simplest)

No Ingress configuration needed. Just forward ports directly:

```bash
# YSQL
kubectl port-forward -n dev svc/yb-tserver-service 5433:5433

# Master UI
kubectl port-forward -n dev svc/yb-master-ui 7000:7000
```

The `make connect-dev-ysql` and `make connect-dev-ui` commands do this automatically.

### Option 2: Ingress with /etc/hosts

Add the following to `/etc/hosts`:

```
# YugabyteDB Ingress (use minikube ip or 127.0.0.1 with minikube tunnel)
127.0.0.1  yb-dev.local
127.0.0.1  yb-prod.local
```

Then start minikube tunnel (required for Ingress on macOS):

```bash
minikube tunnel
```

Access the Master UI at `http://yb-dev.local`.

## On-Prem Considerations

At work on on-prem Kubernetes:
- The NGINX Ingress Controller is likely already installed cluster-wide
- DNS entries (`yb-dev.example.com`) would point to the Ingress Controller's external IP
- TCP routing may use a dedicated TCP Ingress Controller or external load balancer
- The Ingress resource pattern remains the same; only hostnames and ports change
- Consider using `ExternalDNS` to automate DNS record creation
