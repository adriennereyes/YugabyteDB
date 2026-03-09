output "ui_hostname" {
  description = "Hostname for the YugabyteDB Master Web UI"
  value       = "yb-${var.environment}.local"
}

output "ysql_port" {
  description = "External port for YSQL access"
  value       = var.ysql_external_port
}

output "ycql_port" {
  description = "External port for YCQL access"
  value       = var.ycql_external_port
}

output "ingress_name" {
  description = "Name of the Ingress resource"
  value       = kubernetes_ingress_v1.yugabyte_ui.metadata[0].name
}
