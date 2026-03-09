.PHONY: setup start stop deploy-dev deploy-prod destroy-dev destroy-prod status \
       connect-dev-ysql connect-dev-ycql connect-dev-ui \
       connect-prod-ysql connect-prod-ycql connect-prod-ui

# --- Setup ---

setup: ## Install prerequisites (minikube, helm, terraform)
	./scripts/setup-prerequisites.sh

start: ## Start minikube and enable NGINX Ingress
	./scripts/start-minikube.sh

stop: ## Stop minikube
	minikube stop

# --- Deploy ---

deploy-dev: ## Deploy YugabyteDB to dev (single-node, RF=1)
	./scripts/deploy.sh dev

deploy-prod: ## Deploy YugabyteDB to prod (3-node HA, RF=3)
	./scripts/deploy.sh prod

# --- Destroy ---

destroy-dev: ## Destroy dev environment
	./scripts/destroy.sh dev

destroy-prod: ## Destroy prod environment
	./scripts/destroy.sh prod

# --- Status ---

status: ## Show status of all environments
	./scripts/status.sh

# --- Connect (Dev) ---

connect-dev-ysql: ## Port-forward YSQL (5433) for dev
	./scripts/connect.sh dev ysql

connect-dev-ycql: ## Port-forward YCQL (9042) for dev
	./scripts/connect.sh dev ycql

connect-dev-ui: ## Port-forward Master UI (7000) for dev
	./scripts/connect.sh dev ui

# --- Connect (Prod) ---

connect-prod-ysql: ## Port-forward YSQL (5433) for prod
	./scripts/connect.sh prod ysql

connect-prod-ycql: ## Port-forward YCQL (9042) for prod
	./scripts/connect.sh prod ycql

connect-prod-ui: ## Port-forward Master UI (7000) for prod
	./scripts/connect.sh prod ui

# --- Help ---

help: ## Show this help message
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | sort | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "\033[36m%-20s\033[0m %s\n", $$1, $$2}'
