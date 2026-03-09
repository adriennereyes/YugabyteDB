# Dev environment — single-node YugabyteDB (RF=1)
# Minimal resources for local development on minikube.

environment = "dev"

# Helm chart
chart_version    = "2024.2.3"
helm_values_path = "../../../helm/values"

# Single-node deployment
master_replicas  = 1
tserver_replicas = 1

# NGINX TCP proxy ports for dev
# These are the external ports that NGINX Ingress forwards to YugabyteDB.
# Connect with: ysqlsh -h $(minikube ip) -p 5433
ysql_external_port = 5433
ycql_external_port = 9042
