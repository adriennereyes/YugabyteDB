variable "kube_context" {
  description = "Kubernetes context to use"
  type        = string
  default     = "minikube"
}

variable "environment" {
  description = "Environment name"
  type        = string
  default     = "prod"
}

variable "chart_version" {
  description = "YugabyteDB Helm chart version"
  type        = string
}

variable "helm_values_path" {
  description = "Path to Helm values directory"
  type        = string
}

variable "master_replicas" {
  description = "Number of YB-Master replicas"
  type        = number
}

variable "tserver_replicas" {
  description = "Number of YB-TServer replicas"
  type        = number
}

variable "ysql_external_port" {
  description = "External port for YSQL access"
  type        = number
}

variable "ycql_external_port" {
  description = "External port for YCQL access"
  type        = number
}
