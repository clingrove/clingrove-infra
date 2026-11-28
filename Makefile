.PHONY: help init config lint gitleaks ci up down ps psql

LINT_PATHS := compose.yml .github/ $(wildcard config/)

help: ## List targets
	@grep -E '^[a-z]+:.*## ' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  %-8s %s\n", $$1, $$2}'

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

up: ## Start the stack and wait until healthy
	docker compose up -d --wait

down: ## Stop the stack (volumes are kept)
	docker compose down

ps: ## Show service status
	docker compose ps

psql: ## Open psql as the postgres superuser
	docker compose exec postgres psql -U postgres
