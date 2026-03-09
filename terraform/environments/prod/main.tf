terraform {
  required_version = ">= 1.5.0"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.35"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.17"
    }
  }
}

provider "kubernetes" {
  config_path    = "~/.kube/config"
  config_context = var.kube_context
}

provider "helm" {
  kubernetes {
    config_path    = "~/.kube/config"
    config_context = var.kube_context
  }
}

# --- Modules ---

module "namespace" {
  source      = "../../modules/namespace"
  environment = var.environment
}

module "yugabyte" {
  source           = "../../modules/yugabyte"
  namespace        = module.namespace.namespace_name
  environment      = var.environment
  chart_version    = var.chart_version
  helm_values_path = var.helm_values_path
  master_replicas  = var.master_replicas
  tserver_replicas = var.tserver_replicas
}

module "ingress" {
  source             = "../../modules/ingress"
  namespace          = module.namespace.namespace_name
  environment        = var.environment
  ysql_external_port = var.ysql_external_port
  ycql_external_port = var.ycql_external_port

  depends_on = [module.yugabyte]
}
