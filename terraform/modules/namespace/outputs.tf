output "namespace_name" {
  description = "The name of the created namespace"
  value       = kubernetes_namespace_v1.environment.metadata[0].name
}
