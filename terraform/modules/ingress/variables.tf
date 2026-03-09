variable "namespace" {
  description = "Kubernetes namespace where YugabyteDB is deployed"
  type        = string
}

variable "environment" {
  description = "Environment name (dev or prod)"
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "Environment must be 'dev' or 'prod'."
  }
}

variable "master_ui_service" {
  description = "Name of the YB Master UI Kubernetes service"
  type        = string
  default     = "yb-master-ui"
}

variable "tserver_service" {
  description = "Name of the YB TServer Kubernetes service"
  type        = string
  default     = "yb-tserver-service"
}

variable "ysql_external_port" {
  description = "External port for YSQL (PostgreSQL-compatible) access via NGINX TCP proxy"
  type        = number

  validation {
    condition     = var.ysql_external_port > 0 && var.ysql_external_port < 65536
    error_message = "ysql_external_port must be a valid port number (1-65535)."
  }
}

variable "ycql_external_port" {
  description = "External port for YCQL (Cassandra-compatible) access via NGINX TCP proxy"
  type        = number

  validation {
    condition     = var.ycql_external_port > 0 && var.ycql_external_port < 65536
    error_message = "ycql_external_port must be a valid port number (1-65535)."
  }
}
