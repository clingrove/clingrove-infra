.PHONY: help init config lint gitleaks ci rabbit-definitions up down up-obs loki-ready ps psql db-bootstrap test-db test-keycloak

LINT_PATHS := compose.yml .github/ $(wildcard config/)

help: ## List targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  %-13s %s\n", $$1, $$2}'

init: ## Create missing secrets listed in secrets.manifest
	@sh scripts/init-secrets.sh

config: ## Validate compose.yml
	docker compose config -q

lint: ## Lint YAML (compose.yml, .github/, config/)
	yamllint -s $(LINT_PATHS)

gitleaks: ## Scan git history for secrets (skipped if gitleaks is not installed)
	@if command -v gitleaks >/dev/null 2>&1; then \
		gitleaks git --config .gitleaks.toml --redact .; \
	else \
		echo "gitleaks not installed; skipping secret scan (CI still runs it)"; \
	fi

ci: init config lint gitleaks ## Run the CI checks locally

rabbit-definitions: ## Render generated/rabbitmq-definitions.json from services.txt and secrets
	@bash scripts/render-rabbitmq-definitions.sh

up: rabbit-definitions ## Start the stack and wait until healthy
	docker compose up -d --wait

up-obs: rabbit-definitions ## Start the stack plus the observability profile (Loki, Alloy, Grafana)
	docker compose --profile observability up -d --wait

down: ## Stop the stack, all profiles included (volumes are kept)
	docker compose --profile observability down

loki-ready: ## Wait for Loki /ready (checked from the internal network; the image has no wget)
	docker run --rm --network clingrove_internal curlimages/curl:8.17.0 -sf --retry 30 --retry-delay 2 --retry-all-errors http://loki:3100/ready

ps: ## Show service status
	docker compose ps

psql: ## Open psql as the postgres superuser
	docker compose exec postgres psql -U postgres

db-bootstrap: ## Re-run the DB bootstrap on the running postgres (idempotent)
	@if [ -z "$$(docker compose ps -q --status running postgres 2>/dev/null)" ]; then \
		echo "postgres is not running; start the stack first with: make up" >&2; \
		exit 1; \
	fi
	MSYS_NO_PATHCONV=1 docker compose exec -T postgres /clingrove-db/bootstrap.sh

test-db: ## Run the DB isolation test against the running postgres (tests/db-isolation.sh)
	@bash tests/db-isolation.sh

test-keycloak: ## Run the Keycloak persistence smoke test against the running stack (tests/keycloak-smoke.sh)
	@bash tests/keycloak-smoke.sh
