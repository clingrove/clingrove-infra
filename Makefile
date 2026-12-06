.DEFAULT_GOAL := help

COMPOSE     := docker compose
COMPOSE_ALL := $(COMPOSE) --profile observability --profile apps
COMPOSE_APPS := $(COMPOSE) --profile apps
LINT_PATHS  := compose.yml .github/ $(wildcard config/)
# Sibling repo with the realm files (keycloak-config mounts <dir>/realm).
CLINGROVE_KEYCLOAK_DIR ?= ../clingrove-keycloak
export CLINGROVE_KEYCLOAK_DIR
# Sibling repo with the gateway and the dev echo stub (profile 'apps' builds from it).
CLINGROVE_GATEWAY_DIR ?= ../clingrove-api-gateway
export CLINGROVE_GATEWAY_DIR
# Sibling repo of tenant-admin (built unless TENANT_ADMIN_IMAGE names a published image).
CLINGROVE_TENANT_ADMIN_DIR ?= ../clingrove-tenant-admin
export CLINGROVE_TENANT_ADMIN_DIR
TENANT_ADMIN_IMAGE ?=
export TENANT_ADMIN_IMAGE
# Sibling repo of the web apps (CLG-146). Each app is built from it unless its image var
# names a published image.
CLINGROVE_WEB_DIR ?= ../clingrove-web
export CLINGROVE_WEB_DIR
WEB_CLINIC_IMAGE ?=
export WEB_CLINIC_IMAGE
WEB_PLATFORM_IMAGE ?=
export WEB_PLATFORM_IMAGE
# Long-running services of profile 'apps'. Override to start fewer, e.g. CI e3-e2e:
# make up-apps APPS_SERVICES="gateway echo-stub" (no tenant-admin or web repo/image needed).
APPS_SERVICES ?= gateway echo-stub tenant-admin web-clinic web-platform
WITH_TENANT_ADMIN := $(filter tenant-admin,$(APPS_SERVICES))
# Web apps that are built from CLINGROVE_WEB_DIR / pulled from their *_IMAGE.
WEB_BUILD := $(if $(WEB_CLINIC_IMAGE),,$(filter web-clinic,$(APPS_SERVICES))) $(if $(WEB_PLATFORM_IMAGE),,$(filter web-platform,$(APPS_SERVICES)))
WEB_PULL  := $(if $(WEB_CLINIC_IMAGE),$(filter web-clinic,$(APPS_SERVICES))) $(if $(WEB_PLATFORM_IMAGE),$(filter web-platform,$(APPS_SERVICES)))

.PHONY: help init check-secrets config lint gitleaks ci doctor rabbit-definitions \
	check-keycloak-repo check-gateway-repo check-tenant-admin-repo check-web-repo up up-obs up-apps down-apps kc-apply down reset logs loki-ready ps psql db-bootstrap \n	test-db test-keycloak test-keycloak-config test-mailpit test-apps test-e3 test

help: ## List targets (default)
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  %-18s %s\n", $$1, $$2}'

# --- Setup and checks -------------------------------------------------------------------

init: ## Create missing secrets listed in secrets.manifest
	@sh scripts/init-secrets.sh

check-secrets: ## Fail if a secret from secrets.manifest is missing or empty
	@missing=$$(tr -d '\r' < secrets.manifest | sed 's/^[[:space:]]*//;s/[[:space:]]*$$//' \
		| grep -vE '^(#|$$)' | sed 's/:key32$$//' | while read -r n; do [ -s "secrets/$$n" ] || echo "$$n"; done); \
	if [ -n "$$missing" ]; then \
		echo "missing secrets: $$(echo $$missing)" >&2; \
		echo "run: make init" >&2; \
		exit 1; \
	fi

config: ## Validate compose.yml
	$(COMPOSE) config -q

lint: ## Lint YAML (compose.yml, .github/, config/)
	yamllint -s $(LINT_PATHS)

gitleaks: ## Scan git history for secrets (skipped if gitleaks is not installed)
	@if command -v gitleaks >/dev/null 2>&1; then \
		gitleaks git --config .gitleaks.toml --redact .; \
	else \
		echo "gitleaks not installed; skipping secret scan (CI still runs it)"; \
	fi

ci: init config lint gitleaks ## Run the CI checks locally

doctor: ## Check tools (docker, compose v2, make, openssl, jq, curl) and free ports
	@bash scripts/doctor.sh

# --- Stack lifecycle --------------------------------------------------------------------

rabbit-definitions: check-secrets ## Render generated/rabbitmq-definitions.json from services.txt and secrets
	@bash scripts/render-rabbitmq-definitions.sh

check-keycloak-repo: ## Fail unless the sibling repo clingrove-keycloak (realm/) is present
	@if [ ! -d "$(CLINGROVE_KEYCLOAK_DIR)/realm/base" ]; then 		echo "clingrove-keycloak not found: $(CLINGROVE_KEYCLOAK_DIR)/realm/base is missing" >&2; 		echo "clone it next to this repo (git clone <url> ../clingrove-keycloak)" >&2; 		echo "or set CLINGROVE_KEYCLOAK_DIR=<path to clingrove-keycloak>" >&2; 		exit 1; 	fi

# keycloak-config is a one-shot service: start the long-running services and wait for
# them, then apply the realm with kc-apply (exit code = config-cli exit code).
up: rabbit-definitions check-keycloak-repo ## Start postgres, rabbitmq, keycloak, mailpit, wait until healthy, apply the realm
	$(COMPOSE) up -d --wait postgres rabbitmq keycloak mailpit
	@$(MAKE) --no-print-directory kc-apply

up-obs: rabbit-definitions check-keycloak-repo ## Start the stack plus observability (Loki, Alloy, Grafana), apply the realm
	$(COMPOSE_ALL) up -d --wait postgres rabbitmq keycloak mailpit loki alloy grafana
	@$(MAKE) --no-print-directory kc-apply

check-gateway-repo: ## Fail unless the sibling repo clingrove-api-gateway is present
	@if [ ! -f "$(CLINGROVE_GATEWAY_DIR)/gradlew" ] || [ ! -f "$(CLINGROVE_GATEWAY_DIR)/dev/echo-stub/Dockerfile" ]; then 		echo "clingrove-api-gateway not found: $(CLINGROVE_GATEWAY_DIR) has no gradlew or dev/echo-stub/Dockerfile" >&2; 		echo "clone it next to this repo (git clone <url> ../clingrove-api-gateway)" >&2; 		echo "or set CLINGROVE_GATEWAY_DIR=<path to clingrove-api-gateway>" >&2; 		exit 1; 	fi

check-tenant-admin-repo: ## Fail unless the sibling repo clingrove-tenant-admin is present (skipped with TENANT_ADMIN_IMAGE or without tenant-admin in APPS_SERVICES)
	@if [ -n "$(WITH_TENANT_ADMIN)" ] && [ -z "$(TENANT_ADMIN_IMAGE)" ] && [ ! -f "$(CLINGROVE_TENANT_ADMIN_DIR)/gradlew" ]; then 		echo "clingrove-tenant-admin not found: $(CLINGROVE_TENANT_ADMIN_DIR) has no gradlew" >&2; 		echo "clone it next to this repo, set CLINGROVE_TENANT_ADMIN_DIR=<path>," >&2; 		echo "or set TENANT_ADMIN_IMAGE=<image> to run a published image" >&2; 		exit 1; 	fi

check-web-repo: ## Fail unless the sibling repo clingrove-web is present (skipped when no web app is built)
	@if [ -n "$(strip $(WEB_BUILD))" ] && [ ! -f "$(CLINGROVE_WEB_DIR)/Dockerfile" ]; then 		echo "clingrove-web not found: $(CLINGROVE_WEB_DIR) has no Dockerfile" >&2; 		echo "clone it next to this repo, set CLINGROVE_WEB_DIR=<path>," >&2; 		echo "or set WEB_CLINIC_IMAGE / WEB_PLATFORM_IMAGE to run published images" >&2; 		exit 1; 	fi

# The Dockerfiles copy prebuilt jars, so build them first (needs gpr.user/gpr.key, see the
# gateway README). Runs `make up` first: the apps wait for healthy postgres/rabbitmq/keycloak.
# tenant-admin: built from CLINGROVE_TENANT_ADMIN_DIR, or pulled when TENANT_ADMIN_IMAGE is set.
# web-clinic / web-platform: built from CLINGROVE_WEB_DIR (npm build inside Docker), or pulled
# when WEB_CLINIC_IMAGE / WEB_PLATFORM_IMAGE is set.
up-apps: check-gateway-repo check-tenant-admin-repo check-web-repo up ## Build/pull the apps (gateway, echo-stub, tenant-admin, web-clinic, web-platform) and start profile 'apps' (gateway on 127.0.0.1:8080)
	cd "$(CLINGROVE_GATEWAY_DIR)" && ./gradlew -q bootJar :dev:echo-stub:bootJar
	$(COMPOSE_APPS) build gateway echo-stub
ifneq ($(WITH_TENANT_ADMIN),)
ifeq ($(strip $(TENANT_ADMIN_IMAGE)),)
	cd "$(CLINGROVE_TENANT_ADMIN_DIR)" && ./gradlew -q bootJar
	$(COMPOSE_APPS) build tenant-admin
else
	$(COMPOSE_APPS) pull tenant-admin
endif
endif
ifneq ($(strip $(WEB_BUILD)),)
	$(COMPOSE_APPS) build $(strip $(WEB_BUILD))
endif
ifneq ($(strip $(WEB_PULL)),)
	$(COMPOSE_APPS) pull $(strip $(WEB_PULL))
endif
	$(COMPOSE_APPS) up -d --no-build --wait $(APPS_SERVICES)

down-apps: ## Stop profile 'apps' only (gateway, echo-stub, tenant-admin, web apps); the rest of the stack keeps running
	$(COMPOSE_APPS) stop $(APPS_SERVICES)
	$(COMPOSE_APPS) rm -f $(APPS_SERVICES)

logs-apps: ## Follow logs of profile 'apps' services (gateway, echo-stub, tenant-admin, ...)
	$(COMPOSE_APPS) logs -f $$({ $(COMPOSE_APPS) config --services; $(COMPOSE) config --services; } | sort | uniq -u)

kc-apply: check-secrets check-keycloak-repo ## Apply the realm with keycloak-config-cli (idempotent; keycloak must be up)
	$(COMPOSE) run --rm keycloak-config

down: ## Stop the stack, all profiles included (volumes are kept)
	$(COMPOSE_ALL) down

reset: ## DESTRUCTIVE: stop all profiles and delete volumes (asks 'yes'; CI: RESET_CONFIRM=yes)
	@confirm="$(RESET_CONFIRM)"; \
	if [ "$$confirm" != "yes" ]; then \
		printf 'This deletes all stack volumes (postgres, rabbitmq, keycloak, loki, grafana data).\n'; \
		printf 'secrets/ is kept. Type yes to continue: '; \
		read -r confirm || confirm=""; \
	fi; \
	if [ "$$confirm" != "yes" ]; then \
		echo "reset aborted; nothing changed"; \
		exit 1; \
	fi
	$(COMPOSE_ALL) down -v
	@echo "reset done; secrets/ kept. Start again with: make up"

logs: ## Follow logs of all services, or one with s=<service>
	$(COMPOSE_ALL) logs -f $(s)

loki-ready: ## Wait for Loki /ready (checked from the internal network; the image has no wget)
	docker run --rm --network clingrove_internal curlimages/curl:8.17.0 -sf --retry 30 --retry-delay 2 --retry-all-errors http://loki:3100/ready

ps: ## Show service status (all profiles)
	$(COMPOSE_ALL) ps

psql: ## Open psql as the postgres superuser
	$(COMPOSE) exec postgres psql -U postgres

db-bootstrap: ## Re-run the DB bootstrap on the running postgres (idempotent)
	@if [ -z "$$($(COMPOSE) ps -q --status running postgres 2>/dev/null)" ]; then \
		echo "postgres is not running; start the stack first with: make up" >&2; \
		exit 1; \
	fi
	MSYS_NO_PATHCONV=1 $(COMPOSE) exec -T postgres /clingrove-db/bootstrap.sh

# --- Tests ------------------------------------------------------------------------------

test-db: ## Run the DB isolation test against the running postgres (tests/db-isolation.sh)
	@bash tests/db-isolation.sh

test-keycloak: ## Run the Keycloak persistence smoke test against the running stack (tests/keycloak-smoke.sh)
	@bash tests/keycloak-smoke.sh

test-keycloak-config: ## Run kc-apply twice and check the clingrove realm (tests/keycloak-config.sh)
	@bash tests/keycloak-config.sh

test-mailpit: ## Send a password-reset email for doctor.a@dev.local and wait for it in Mailpit (tests/mailpit.sh)
	@bash tests/mailpit.sh

test-apps: ## Gateway -> echo-stub smoke test with a doctor.a token (tests/apps-smoke.sh; needs make up-apps)
	@bash tests/apps-smoke.sh

test-e3: ## E3 end-to-end test: 15 gateway/Keycloak checks (scripts/test-e3.sh; needs make up-apps)
	@bash scripts/test-e3.sh

test: test-db test-keycloak test-keycloak-config test-mailpit ## Run all stack tests (test-db, test-keycloak, test-keycloak-config, test-mailpit)
