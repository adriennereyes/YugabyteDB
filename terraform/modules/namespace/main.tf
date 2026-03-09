resource "kubernetes_namespace_v1" "environment" {
  metadata {
    name = var.environment

    labels = {
      "app.kubernetes.io/managed-by" = "terraform"
      "app.kubernetes.io/part-of"    = "yugabytedb"
      "environment"                  = var.environment
    }
  }
}
