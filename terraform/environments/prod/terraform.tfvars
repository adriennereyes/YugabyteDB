# Prod environment — 3-node HA YugabyteDB (RF=3)
# Production-like deployment with data replication across 3 tservers.
# On minikube (8GB), run this environment alone (destroy dev first).
# On real clusters, increase resources in helm/values/prod.yaml.

environment = "prod"

# Helm chart
chart_version    = "2024.2.3"
helm_values_path = "../../../helm/values"

# HA deployment (3 replicas)
master_replicas  = 3
tserver_replicas = 3

# NGINX TCP proxy ports for prod
# Offset from dev ports to allow both environments' configs to coexist.
# Connect with: ysqlsh -h $(minikube ip) -p 25433
ysql_external_port = 25433
ycql_external_port = 29042
