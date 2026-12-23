.DEFAULT_GOAL := help

COMPOSE     := docker compose
COMPOSE_ALL := $(COMPOSE) --profile observability --profile apps
COMPOSE_APPS := $(COMPOSE) --profile apps
LINT_PATHS  := compose.yml .github/ $(wildcard config/) $(wildcard stack/)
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
CLINGROVE_OCR_DIR ?= ../clingrove-ocr
export CLINGROVE_OCR_DIR
OCR_IMAGE ?=
export OCR_IMAGE
# Sibling repo of patient (built unless PATIENT_IMAGE names a published image).
CLINGROVE_PATIENT_DIR ?= ../clingrove-patient
export CLINGROVE_PATIENT_DIR
PATIENT_IMAGE ?=
export PATIENT_IMAGE
# Long-running services of profile 'apps'. Override to start fewer, e.g. CI e3-e2e:
# make up-apps APPS_SERVICES="gateway echo-stub" (no tenant-admin or web repo/image needed).
APPS_SERVICES ?= gateway echo-stub tenant-admin web-clinic web-platform
WITH_TENANT_ADMIN := $(filter tenant-admin,$(APPS_SERVICES))
WITH_OCR          := $(filter clingrove-ocr,$(APPS_SERVICES))
WITH_PATIENT      := $(filter patient,$(APPS_SERVICES))
# Web apps that are built from CLINGROVE_WEB_DIR / pulled from their *_IMAGE.
WEB_BUILD := $(if $(WEB_CLINIC_IMAGE),,$(filter web-clinic,$(APPS_SERVICES))) $(if $(WEB_PLATFORM_IMAGE),,$(filter web-platform,$(APPS_SERVICES)))
WEB_PULL  := $(if $(WEB_CLINIC_IMAGE),$(filter web-clinic,$(APPS_SERVICES))) $(if $(WEB_PLATFORM_IMAGE),$(filter web-platform,$(APPS_SERVICES)))
# IDE mode (CLG-148, docs/running/ide.md): services in IDE= run in your IDE, the web apps
# always do (4200 clinic, 4201 platform); everything else stays in Docker.
IDE_TABLE  := config/ide-services.txt
IDE        ?=
# Helpers (5th column of the table, comma-separated) of the services in IDE=: they run in
# Docker while their service is in your IDE, e.g. clingrove-ocr for patient.
IDE_HELPERS := $(sort $(shell tr -d '\r' < $(IDE_TABLE) | awk -v ide=" $(IDE) " '$$1 ~ /^[a-z]/ && NF >= 5 && index(ide, " " $$1 " ") { gsub(",", " ", $$5); print $$5 }'))
IDE_DOCKER := $(filter-out web-clinic web-platform $(IDE),$(APPS_SERVICES)) $(filter-out $(APPS_SERVICES),$(IDE_HELPERS))

.PHONY: help init check-secrets config lint gitleaks ci doctor rabbit-definitions secrets-test secrets-test-swarm \
	check-keycloak-repo check-gateway-repo check-tenant-admin-repo check-web-repo up up-obs up-apps redeploy down-apps kc-apply down reset logs loki-ready ps psql db-bootstrap \
	up-ide ide-env smoke-s2s test-db test-keycloak test-keycloak-config test-mailpit test-apps test-ide test-e3 test \
	stack-check stack-up-local stack-down-local stack-reset-local stack-super-user-local stack-smoke-local \
	stack-up-local-https stack-smoke-local-https stack-db-check stack-db-bootstrap \
	stack-mail-staging stack-keycloak-permissions stack-super-user deploy-staging

help: ## List targets (default)
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  %-18s %s\n", $$1, $$2}'

# --- Setup and checks -------------------------------------------------------------------

init: ## Create missing secrets listed in secrets.manifest
	@sh scripts/init-secrets.sh

check-secrets: ## Fail if a secret from secrets.manifest is missing or empty
	@missing=$$(tr -d '\r' < secrets.manifest | sed 's/^[[:space:]]*//;s/[[:space:]]*$$//' \
		| grep -vE '^(#|$$)' | sed 's/:.*$$//' | while read -r n; do [ -s "secrets/$$n" ] || echo "$$n"; done); \
	if [ -n "$$missing" ]; then \
		echo "missing secrets: $$(echo $$missing)" >&2; \
		echo "run: make init" >&2; \
		exit 1; \
	fi

config: ## Validate compose.yml
	$(COMPOSE) config -q

lint: ## Lint YAML (compose.yml, .github/, config/, stack/)
	yamllint -s $(LINT_PATHS)

gitleaks: ## Scan git history for secrets (skipped if gitleaks is not installed)
	@if command -v gitleaks >/dev/null 2>&1; then \
		gitleaks git --config .gitleaks.toml --redact .; \
	else \
		echo "gitleaks not installed; skipping secret scan (CI still runs it)"; \
	fi

ci: init config lint stack-check secrets-test gitleaks ## Run the CI checks locally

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
ifneq ($(WITH_OCR),)
ifeq ($(strip $(OCR_IMAGE)),)
	cd "$(CLINGROVE_OCR_DIR)" && ./gradlew -q bootJar
	$(COMPOSE_APPS) build clingrove-ocr
else
	$(COMPOSE_APPS) pull clingrove-ocr
endif
endif
ifneq ($(WITH_PATIENT),)
ifeq ($(strip $(PATIENT_IMAGE)),)
	cd "$(CLINGROVE_PATIENT_DIR)" && ./gradlew -q bootJar
	$(COMPOSE_APPS) build patient
else
	$(COMPOSE_APPS) pull patient
endif
endif
ifneq ($(strip $(WEB_BUILD)),)
	$(COMPOSE_APPS) build $(strip $(WEB_BUILD))
endif
ifneq ($(strip $(WEB_PULL)),)
	$(COMPOSE_APPS) pull $(strip $(WEB_PULL))
endif
	$(COMPOSE_APPS) up -d --no-build --wait $(APPS_SERVICES)
	@echo "run make smoke-s2s to check service-to-service calls"

# Rebuilds and restarts only the apps in s= (e.g. after merging a fix): the jar (Gradle
# services, unless their *_IMAGE is set), then the image (built, or pulled when *_IMAGE is
# set), then up --no-build --wait for those services only. Everything is checked before
# anything runs: no s, an unknown name, a stack service or a missing repo exits 1 with
# nothing changed. PULL=1 first runs git pull --ff-only in the repos it builds from, and
# refuses if one of them has uncommitted changes.
# Table: service -> repo, Gradle task ('-' = no jar, the Dockerfile builds it), image var.
REDEPLOY_NAMES := gateway echo-stub tenant-admin patient clingrove-ocr web-clinic web-platform
REDEPLOY_STACK := postgres rabbitmq keycloak keycloak-config mailpit loki alloy grafana
redeploy: ## Rebuild and restart only the named apps, s="patient tenant-admin" (PULL=1: git pull --ff-only first)
	@if [ -z "$(strip $(s))" ]; then \
		echo 'usage: make redeploy s="<service> ..." [PULL=1]' >&2; \
		echo "services: $(REDEPLOY_NAMES)" >&2; \
		exit 1; \
	fi; \
	jars=""; build=""; pull=""; repos=""; \
	for svc in $(s); do \
		case "$$svc" in \
		gateway)       dir="$(CLINGROVE_GATEWAY_DIR)";      task=bootJar;                img="";; \
		echo-stub)     dir="$(CLINGROVE_GATEWAY_DIR)";      task=:dev:echo-stub:bootJar; img="";; \
		tenant-admin)  dir="$(CLINGROVE_TENANT_ADMIN_DIR)"; task=bootJar;                img="$(TENANT_ADMIN_IMAGE)";; \
		patient)       dir="$(CLINGROVE_PATIENT_DIR)";      task=bootJar;                img="$(PATIENT_IMAGE)";; \
		clingrove-ocr) dir="$(CLINGROVE_OCR_DIR)";          task=bootJar;                img="$(OCR_IMAGE)";; \
		web-clinic)    dir="$(CLINGROVE_WEB_DIR)";          task=-;                      img="$(WEB_CLINIC_IMAGE)";; \
		web-platform)  dir="$(CLINGROVE_WEB_DIR)";          task=-;                      img="$(WEB_PLATFORM_IMAGE)";; \
		*) \
			case " $(REDEPLOY_STACK) " in \
			*" $$svc "*) echo "$$svc is a stack service, not an app; restart it with make up (nothing changed)" >&2;; \
			*) echo "unknown service: $$svc (nothing changed)" >&2;; \
			esac; \
			echo "services: $(REDEPLOY_NAMES)" >&2; \
			exit 1;; \
		esac; \
		if [ -n "$$img" ]; then pull="$$pull $$svc"; continue; fi; \
		if [ "$$task" = "-" ]; then need="$$dir/Dockerfile"; else need="$$dir/gradlew"; fi; \
		if [ ! -f "$$need" ]; then \
			echo "repo for $$svc not found: $$need is missing (nothing changed)" >&2; \
			echo "clone it next to this repo, set its CLINGROVE_*_DIR, or set its *_IMAGE" >&2; \
			exit 1; \
		fi; \
		build="$$build $$svc"; \
		[ "$$task" = "-" ] || jars="$$jars $$dir|$$task"; \
		case " $$repos " in *" $$dir "*) ;; *) repos="$$repos $$dir";; esac; \
	done; \
	if [ "$(PULL)" = "1" ]; then \
		for dir in $$repos; do \
			if [ -n "$$(git -C "$$dir" status --porcelain)" ]; then \
				echo "$$dir has uncommitted changes; commit or stash them, or run without PULL=1 (nothing changed)" >&2; \
				exit 1; \
			fi; \
		done; \
		for dir in $$repos; do \
			echo "git -C $$dir pull --ff-only"; \
			git -C "$$dir" pull --ff-only || exit $$?; \
		done; \
	fi; \
	for j in $$jars; do \
		dir="$${j%|*}"; task="$${j##*|}"; \
		echo "cd $$dir && ./gradlew -q $$task"; \
		(cd "$$dir" && ./gradlew -q $$task) || exit $$?; \
	done; \
	if [ -n "$$build" ]; then echo "$(COMPOSE_APPS) build$$build"; $(COMPOSE_APPS) build $$build || exit $$?; fi; \
	if [ -n "$$pull" ]; then echo "$(COMPOSE_APPS) pull$$pull"; $(COMPOSE_APPS) pull $$pull || exit $$?; fi; \
	echo "$(COMPOSE_APPS) up -d --no-build --wait $(strip $(s))"; \
	$(COMPOSE_APPS) up -d --no-build --wait $(s)

# Stops and removes the containers of the services in IDE= and of the web apps (each service
# runs in one place), then runs up-apps for the rest with the gateway pointed at
# host.docker.internal for them and a 10m response timeout (breakpoints). make up-apps
# afterwards recreates the gateway with the container defaults and 10s.
up-ide: ## IDE mode: IDE="tenant-admin ..." and the web apps run in your IDE, the rest in Docker (docs/running/ide.md)
	@valid="$$(tr -d '\r' < $(IDE_TABLE) | awk '$$1 !~ /^#/ && NF {printf "%s ", $$1}')"; \
	envs=""; \
	for s in $(IDE); do \
		line="$$(tr -d '\r' < $(IDE_TABLE) | awk -v s="$$s" '$$1 == s {print $$2, $$4}')"; \
		if [ -z "$$line" ]; then \
			echo "unknown service in IDE=: $$s" >&2; \
			echo "valid names (from $(IDE_TABLE)): $$valid" >&2; \
			exit 1; \
		fi; \
		set -- $$line; envs="$$envs $$2=http://host.docker.internal:$$1"; \
	done; \
	echo "IDE mode: removing the containers that now run in your IDE: $(strip $(IDE) web-clinic web-platform)"; \
	$(COMPOSE_APPS) rm -sf $(IDE) web-clinic web-platform || exit $$?; \
	env $$envs WEB_CLINIC_URI=http://host.docker.internal:4200 WEB_PLATFORM_URI=http://host.docker.internal:4201 \
		GATEWAY_RESPONSE_TIMEOUT=10m GATEWAY_RATE_LIMIT_ANON_CAPACITY=2000 GATEWAY_RATE_LIMIT_ANON_REFILL=1000 \
		$(MAKE) --no-print-directory up-apps APPS_SERVICES="$(IDE_DOCKER)" || exit $$?; \
	echo; \
	echo "IDE mode is up. The gateway (http://app.localhost:8080) now expects in your IDEs:"; \
	for s in $(IDE); do \
		set -- $$(tr -d '\r' < $(IDE_TABLE) | awk -v s="$$s" '$$1 == s {print $$2, $$3}'); \
		echo "  $$s  port $$1, management $$2  (settings: make ide-env s=$$s)"; \
	done; \
	if [ -n "$(strip $(IDE_HELPERS))" ]; then echo "  helpers in Docker for them: $(strip $(IDE_HELPERS))"; fi; \
	echo "  web-clinic    clingrove-web: npm run start:clinic    (port 4200)"; \
	echo "  web-platform  clingrove-web: npm run start:platform  (port 4201)"; \
	echo "Back to everything in Docker: make up-apps"

ide-env: ## Print the environment for one service in your IDE, s=<service> (secret file paths, never values)
	@if [ -z "$(s)" ]; then echo "usage: make ide-env s=<service>" >&2; exit 1; fi; \
	set -- $$(tr -d '\r' < $(IDE_TABLE) | awk -v s="$(s)" '$$1 == s {print $$2, $$3}'); \
	if [ -z "$$1" ]; then \
		echo "unknown service: $(s)" >&2; \
		echo "valid names (from $(IDE_TABLE)): $$(tr -d '\r' < $(IDE_TABLE) | awk '$$1 !~ /^#/ && NF {printf "%s ", $$1}')" >&2; \
		exit 1; \
	fi; \
	[ -d secrets ] || { echo "secrets/ is missing; run: make init" >&2; exit 1; }; \
	secrets_dir="$$(cd secrets && { pwd -W 2>/dev/null || pwd; })"; \
	db="$$(echo "$(s)" | tr '-' '_')"; \
	echo "SERVER_PORT=$$1"; \
	echo "MANAGEMENT_SERVER_PORT=$$2"; \
	echo "DB_URL=jdbc:postgresql://127.0.0.1:5432/clingrove_$$db"; \
	echo "RABBITMQ_HOST=127.0.0.1"; \
	echo "RABBITMQ_PORT=5672"; \
	echo "KC_ISSUER_URI=http://127.0.0.1:8180/realms/clingrove"; \
	echo "KC_JWK_SET_URI=http://127.0.0.1:8180/realms/clingrove/protocol/openid-connect/certs"; \
	echo "KC_BASE_URL=http://127.0.0.1:8180"; \
	echo "TZ=UTC"; \
	echo "CLINGROVE_SECRETS_DIR=$$secrets_dir"; \
	if [ -f "config/ide/$(s).env" ]; then \
		tr -d '\r' < "config/ide/$(s).env" | grep -vE '^[[:space:]]*(#|$$)'; \
	fi

down-apps: ## Stop profile 'apps' only (gateway, echo-stub, tenant-admin, web apps); the rest of the stack keeps running
	$(COMPOSE_APPS) stop $(APPS_SERVICES)
	$(COMPOSE_APPS) rm -f $(APPS_SERVICES)

logs-apps: ## Follow logs of profile 'apps' services (gateway, echo-stub, tenant-admin, ...)
	$(COMPOSE_APPS) logs -f $$({ $(COMPOSE_APPS) config --services; $(COMPOSE) config --services; } | sort | uniq -u)

# After config-cli, apply-admin-permissions.sh (clingrove-keycloak) grants the tenant-admin
# service account its Admin API rights (admin permissions v2), which config-cli cannot write.
# The script reads the password from the file itself: it never appears in argv or output.
kc-apply: check-secrets check-keycloak-repo ## Apply the realm with keycloak-config-cli, then tenant-admin's admin permissions (idempotent; keycloak must be up)
	$(COMPOSE) run --rm keycloak-config
	KC_URL=http://127.0.0.1:8180 CLINGROVE_KC_ADMIN_PASSWORD_FILE=secrets/kc_admin \
		bash "$(CLINGROVE_KEYCLOAK_DIR)/scripts/apply-admin-permissions.sh"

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

test-ide: ## IDE mode check: gateway wiring, no IDE/web containers, ide-env shows no secret, admin route (tests/ide-smoke.sh; needs make up-ide)
	@APPS_SERVICES="$(APPS_SERVICES)" bash tests/ide-smoke.sh

smoke-s2s: ## Service-to-service check in Docker: patient's service token, its iss, clingrove-ocr accepts it (scripts/smoke-s2s.sh)
	@bash scripts/smoke-s2s.sh

test-e3: ## E3 end-to-end test: 15 gateway/Keycloak checks (scripts/test-e3.sh; needs make up-apps)
	@bash scripts/test-e3.sh

test: test-db test-keycloak test-keycloak-config test-mailpit ## Run all stack tests (test-db, test-keycloak, test-keycloak-config, test-mailpit)

# --- Production stack on a local single-node Swarm (CLG-253, docs/production/local-run.md) --

secrets-test: ## Offline tests of scripts/stack/create-secrets.sh and the shared secret code (no Swarm, no age)
	@bash scripts/stack/test-create-secrets.sh

secrets-test-swarm: ## Swarm tests of create-secrets.sh with env test on this machine (needs age; removes only clingrove.env=test secrets)
	@bash scripts/stack/test-create-secrets.sh --swarm

stack-check: ## Check stack/stack.yml, stack.local.yml, stack.proxy.yml, stack.local-https.yml and stack.staging.yml (no secrets, daemon or running stack needed)
	@bash scripts/stack/check.sh

stack-up-local: ## Start the production stack on a single-node Swarm on this machine (dev stack must be down)
	@bash scripts/stack/up-local.sh

stack-up-local-https: ## Start the same stack behind Caddy with its own test certificates (https://app.tls.localhost)
	@bash scripts/stack/up-local.sh --https

stack-down-local: ## Remove the local Swarm stack (HTTP or HTTPS) and its local Docker secrets (volumes and Swarm kept)
	@bash scripts/stack/down-local.sh

stack-reset-local: ## DESTRUCTIVE: stack-down-local, then delete the clingrove_stack_* volumes (asks 'yes'; RESET_CONFIRM=yes)
	@confirm="$(RESET_CONFIRM)"; \
	if [ "$$confirm" != "yes" ]; then \
		printf 'This removes the local Swarm stack and deletes its volumes (clingrove_stack_*: database, RabbitMQ, Loki, Grafana).\n'; \
		printf 'The dev stack volumes and secrets/ are kept. Type yes to continue: '; \
		read -r confirm || confirm=""; \
	fi; \
	if [ "$$confirm" != "yes" ]; then \
		echo "stack-reset-local aborted; nothing changed"; \
		exit 1; \
	fi
	@bash scripts/stack/down-local.sh --volumes

stack-super-user-local: ## Create the local Super User super.local@example.test in the local stack (idempotent)
	@bash scripts/stack/create-super-user-local.sh

stack-smoke-local: ## Smoke tests of the local Swarm stack: s2s, hosts, config.json, headers, routes, Loki
	@bash scripts/stack/smoke-local.sh

stack-smoke-local-https: ## Smoke tests of the local HTTPS stack: the same, plus certificates, redirects, login, admin paths, limits
	@bash scripts/stack/smoke-local.sh --https

# These two work on any stack clingrove the Docker context points to, not only the local one.
stack-db-check: ## Check that the stack's databases, roles and extensions are all there (read-only; docs/production/database.md)
	@bash scripts/stack/db-check.sh

stack-db-bootstrap: ## Re-run db/bootstrap.sh in the stack's postgres: creates what is missing, sets the role passwords again, changes no data
	@bash scripts/stack/db-bootstrap.sh

# No address here: STAGING_SSH comes from the command line or the shell.
stack-mail-staging: ## Read the staging emails at http://localhost:8025 through an SSH tunnel (STAGING_SSH=<ssh target>; docs/production/staging-mail.md)
	@bash scripts/stack/mail-staging.sh

# STAGING_SSH as above. VERSION is a tag of this repo without the v.
deploy-staging: ## Deploy a tagged version to staging over SSH (VERSION=X.Y.Z STAGING_SSH=<ssh target>; docs/production/deploy.md)
	@bash scripts/stack/deploy.sh staging "$(VERSION)"

# Keycloak setup after a deploy (docs/production/keycloak-setup.md), on any stack clingrove.
KC_PERMISSIONS_SCRIPT ?= $(CLINGROVE_KEYCLOAK_DIR)/scripts/apply-admin-permissions.sh
stack-keycloak-permissions: ## Give tenant-admin its admin permissions in the stack's Keycloak (KC_PERMISSIONS_SCRIPT=<path to apply-admin-permissions.sh>)
	@bash scripts/stack/keycloak-permissions.sh "$(KC_PERMISSIONS_SCRIPT)"

# make passes variables given on its command line on to the script's shell.
stack-super-user: ## Create a Super User, who gets a link by email (SU_EMAIL= SU_FIRST= SU_LAST=; new link: SU_EMAIL= SU_RESEND=1)
	@if [ -n "$$SU_RESEND" ]; then \
		bash scripts/stack/create-super-user.sh --resend "$$SU_EMAIL"; \
	else \
		bash scripts/stack/create-super-user.sh "$$SU_EMAIL" "$$SU_FIRST" "$$SU_LAST"; \
	fi
