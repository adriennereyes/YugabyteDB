# HTTP Ingress for YugabyteDB Master Web UI (port 7000)
# Routes yb-<env>.local -> yb-master-ui service
resource "kubernetes_ingress_v1" "yugabyte_ui" {
  metadata {
    name      = "yugabyte-ui"
    namespace = var.namespace

    annotations = {
      "nginx.ingress.kubernetes.io/rewrite-target" = "/"
    }
  }

  spec {
    ingress_class_name = "nginx"

    rule {
      host = "yb-${var.environment}.local"

      http {
        path {
          path      = "/"
          path_type = "Prefix"

          backend {
            service {
              name = var.master_ui_service
              port {
                number = 7000
              }
            }
          }
        }
      }
    }
  }
}

# TCP services ConfigMap for YSQL and YCQL
#
# NGINX Ingress Controller routes TCP traffic via a ConfigMap in the
# ingress-nginx namespace. Each entry maps an external port to a
# namespace/service:port target.
#
# Since this ConfigMap is cluster-wide, each environment uses unique
# external ports to avoid conflicts:
#   dev:  YSQL=5433,  YCQL=9042
#   prod: YSQL=25433, YCQL=29042
resource "kubernetes_config_map_v1" "tcp_services" {
  metadata {
    name      = "tcp-services-${var.environment}"
    namespace = "ingress-nginx"

    labels = {
      "app.kubernetes.io/managed-by" = "terraform"
      "environment"                  = var.environment
    }
  }

  data = {
    "${var.ysql_external_port}" = "${var.namespace}/${var.tserver_service}:5433"
    "${var.ycql_external_port}" = "${var.namespace}/${var.tserver_service}:9042"
  }
}
