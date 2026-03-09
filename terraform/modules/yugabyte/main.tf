resource "helm_release" "yugabyte" {
  name             = "yugabyte"
  repository       = "https://charts.yugabyte.com"
  chart            = "yugabyte"
  version          = var.chart_version
  namespace        = var.namespace
  create_namespace = false
  wait             = true
  timeout          = 600

  # Load shared values first, then environment-specific overrides
  values = [
    file("${var.helm_values_path}/common.yaml"),
    file("${var.helm_values_path}/${var.environment}.yaml"),
  ]

  # Replica counts (can override Helm values via Terraform variables)
  set {
    name  = "replicas.master"
    value = var.master_replicas
  }

  set {
    name  = "replicas.tserver"
    value = var.tserver_replicas
  }

  set {
    name  = "replicas.totalMasters"
    value = var.master_replicas
  }
}
