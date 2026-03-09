variable "namespace" {
  description = "Kubernetes namespace to deploy YugabyteDB into"
  type        = string
}

variable "environment" {
  description = "Environment name (dev or prod) — used to select the Helm values file"
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "Environment must be 'dev' or 'prod'."
  }
}

variable "chart_version" {
  description = "YugabyteDB Helm chart version"
  type        = string
  default     = "2024.2.3"
}

variable "helm_values_path" {
  description = "Path to the directory containing Helm values files (common.yaml, dev.yaml, prod.yaml)"
  type        = string
}

variable "master_replicas" {
  description = "Number of YB-Master replicas (1 for single-node, 3 for HA)"
  type        = number
  default     = 1

  validation {
    condition     = var.master_replicas >= 1
    error_message = "master_replicas must be at least 1."
  }
}

variable "tserver_replicas" {
  description = "Number of YB-TServer replicas (1 for single-node, 3 for HA)"
  type        = number
  default     = 1

  validation {
    condition     = var.tserver_replicas >= 1
    error_message = "tserver_replicas must be at least 1."
  }
}
