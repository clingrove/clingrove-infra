.PHONY: help init config

help: ## List targets
	@grep -E '^[a-z]+:.*## ' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  %-8s %s\n", $$1, $$2}'

init: ## Create missing secrets listed in secrets.manifest
	@sh scripts/init-secrets.sh

config: ## Validate compose.yml
	docker compose config -q
