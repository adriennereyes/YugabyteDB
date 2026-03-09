output "release_name" {
  description = "Helm release name"
  value       = helm_release.yugabyte.name
}

output "release_namespace" {
  description = "Namespace where YugabyteDB is deployed"
  value       = helm_release.yugabyte.namespace
}

output "release_version" {
  description = "Helm chart version deployed"
  value       = helm_release.yugabyte.version
}

output "master_ui_service" {
  description = "Name of the Master UI service"
  value       = "yb-master-ui"
}

output "tserver_service" {
  description = "Name of the TServer service"
  value       = "yb-tserver-service"
}
