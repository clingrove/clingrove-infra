# make reference

Every `make` shortcut in the `Makefile`, the settings you can change, and which shortcuts
run which. Part of the [clingrove-infra docs](../overview.md). New to `make`? Start with
[make and the Makefile](README.md#what-they-are).

Type `make` alone to print every shortcut with a one-line description.

**Contents**

- [Main shortcuts](#main-shortcuts)
- [Helper shortcuts](#helper-shortcuts)
- [Occasional shortcuts](#occasional-shortcuts)
- [Production stack on a local Swarm](#production-stack-on-a-local-swarm)
- [Settings](#settings)
- [Which shortcuts run which](#which-shortcuts-run-which)

The `Makefile` has 54 shortcuts. They fall into four groups:

- **Main**: the ones you type day to day.
- **Helpers**: checks and steps that the main shortcuts run for you. You rarely type them.
- **Occasional**: for looking inside, fixing or testing a running stack.
- **Local Swarm**: the production stack (`stack/stack.yml`) on a single-node Swarm on this laptop.

## Main shortcuts

| You type | When | What happens |
|---|---|---|
| `make doctor` | First time, or when something won't start | Checks that Docker, Compose v2, `make`, `openssl`, `jq` and `curl` are installed. Also checks that ports 5432, 5672, 15672, 8180 and 3000 are free, or used by this stack. Changes nothing. |
| `make init` | First time, and after a new secret is added to `secrets.manifest` | Creates every secret file listed in `secrets.manifest` that doesn't exist yet in `secrets/`, with a random value. Existing files are never overwritten. |
| `make up` | Daily | Checks secrets and the Keycloak repo, builds the RabbitMQ users file, starts postgres, rabbitmq, keycloak and mailpit, waits until they're healthy, then loads the login realm (`kc-apply`). |
| `make up-obs` | When you want to see logs in Grafana | Same as `up`, plus Loki, Alloy and Grafana (Grafana on `127.0.0.1:3000`). |
| `make up-apps` | To run the real app | Runs `up`, builds the gateway, echo-stub and tenant-admin from the sibling repos (Gradle, then Docker image), and starts them. The gateway answers on `127.0.0.1:8080`. Needs Java 21 and a GitHub token, see [Once per machine](../running/README.md#1-once-per-machine). |
| `make up-ide IDE="tenant-admin"` | To debug a service in your IDE | IDE mode, see [Services in your IDE](../running/ide.md). Stops and removes the containers of the services in `IDE=` and of the web apps, then runs `up-apps` for the rest, with the gateway sending those services to `host.docker.internal` (ports from `config/ide-services.txt`), the web apps to `host.docker.internal:4200` and `:4201`, and a 10-minute response timeout so breakpoints don't end in 504. An unknown name stops it and lists the valid ones. `IDE=` can be empty: only the web apps leave Docker. Back to everything in Docker: `make up-apps`. |
| `make ide-env s=tenant-admin` | Once per service, for your IDE's run configuration | Prints the service's environment for your IDE, one `KEY=value` per line: its ports from the service table, postgres, RabbitMQ and Keycloak on `127.0.0.1`, and `CLINGROVE_SECRETS_DIR`, the absolute path of this repo's `secrets/`. Paths only, never secret values. Adds the lines of `config/ide/<service>.env` if that file exists. |
| `make test` | After `up` | Runs the four stack tests in a row: `test-db`, `test-keycloak`, `test-keycloak-config`, `test-mailpit`. |
| `make test-e3` | After `up-apps` | End-to-end test (`scripts/test-e3.sh`): 15 checks of real logins through Keycloak and requests through the gateway. In IDE mode it stops at once with "run make up-apps first": check 12 needs the gateway's 10s timeout. |
| `make down` | End of the day | Stops and removes all containers, every profile included. Data in the volumes is kept. |
| `make reset` | To start again from empty databases | Like `down`, but also **deletes all volumes** (database, RabbitMQ, Loki, Grafana data). Asks you to type `yes` first. `secrets/` is kept. |
| `make ci` | Before you push | Runs the same checks as CI: `init`, `config`, `lint`, `stack-check`, `secrets-test`, `gitleaks`. Needs `yamllint`; `gitleaks` is skipped if it isn't installed. |

## Helper shortcuts

You can type these too, but the main shortcuts already run them.

| Shortcut | Run by | What it does |
|---|---|---|
| `check-secrets` | `rabbit-definitions`, `kc-apply` | Fails and lists the names of any secret in `secrets.manifest` whose file is missing or empty. Tells you to run `make init`. |
| `check-keycloak-repo` | `up`, `up-obs`, `kc-apply` | Fails unless `../clingrove-keycloak/realm/base` exists (or `CLINGROVE_KEYCLOAK_DIR`). The realm files come from there. |
| `check-gateway-repo` | `up-apps` | Fails unless `../clingrove-api-gateway` is there, with its `gradlew` and `dev/echo-stub/Dockerfile`. |
| `check-tenant-admin-repo` | `up-apps` | Fails unless `../clingrove-tenant-admin` is there. Skipped when `TENANT_ADMIN_IMAGE` is set or tenant-admin isn't in `APPS_SERVICES`. |
| `rabbit-definitions` | `up`, `up-obs` | Runs `scripts/render-rabbitmq-definitions.sh`. It writes `generated/rabbitmq-definitions.json`: the RabbitMQ users (one per service, from `db/services.txt`), their password hashes and permissions. RabbitMQ reads this file at every start. |
| `kc-apply` | `up`, `up-obs` | Runs the one-shot `keycloak-config` container, which loads the realm files into Keycloak and exits. Then runs `scripts/apply-admin-permissions.sh` from `clingrove-keycloak`: it gives the tenant-admin service account its Keycloak Admin API rights (admin permissions v2, which config-cli can't set) and prints `apply-admin-permissions: PASS`, with `unchanged` for each part already in place. Without it, invites end `FAILED`. Safe to run again: only what changed is applied. Keycloak must already be running. |
| `stack-check` | `ci` | `scripts/stack/check.sh`: checks `stack/stack.yml` alone, with `stack/stack.local.yml`, with `stack/stack.proxy.yml` and with the files of the HTTPS run and of staging (compose config, no published port in `stack.yml`, only caddy on 80 and 443 with the proxy, Docker socket only for alloy, Clingrove images pinned by digest, `internal` stays `internal: true`, every secret of `stack.yml` is a non-`:dev` name of `secrets.manifest` or `rabbitmq_definitions`). Needs no secrets, daemon or running stack. |
| `secrets-test` | `ci` | `scripts/stack/test-create-secrets.sh`: offline tests of `scripts/stack/create-secrets.sh` and the shared secret code (`:key32` / `:dev` parsing, value formats, `make init` unchanged, the stop cases before age and Docker). Needs no Swarm and no age. |
| `config` | `ci` | `docker compose config -q`: checks that `compose.yml` is valid. Prints nothing if it is. |
| `lint` | `ci` | `yamllint` on `compose.yml`, `.github/` and `config/`: checks YAML style and syntax. |
| `gitleaks` | `ci` | Scans the git history for passwords or keys committed by mistake. Skipped with a message if `gitleaks` isn't installed (CI still runs it). |
| `help` | `make` with nothing after it | Prints every shortcut with its description. |

## Occasional shortcuts

| Shortcut | When | What it does |
|---|---|---|
| `ps` | Is it running? | Lists the stack's containers, every profile included, with their state and health. |
| `logs` | Something fails | Follows the logs of all services. Add `s=<service>` for one, e.g. `make logs s=keycloak`. Stop with Ctrl+C. |
| `logs-apps` | An app fails | Follows the logs of the `apps` services only (gateway, echo-stub, tenant-admin). |
| `down-apps` | Restart only the apps | Stops and removes gateway, echo-stub and tenant-admin. Postgres, RabbitMQ and Keycloak keep running, so the next `up-apps` is faster. |
| `psql` | Look at the database | Opens a SQL prompt in the postgres container as the `postgres` superuser. |
| `db-bootstrap` | After adding a service to `db/services.txt`, a role to `db/extra-roles.txt` or an extension to `db/extensions.txt` | Runs `db/bootstrap.sh` again on the running postgres. It creates any missing database, role or extension and fixes their grants. Safe to repeat. (The bootstrap runs on its own only when the volume is empty.) |
| `loki-ready` | After `up-obs`, before you look at logs | Waits until Loki answers `/ready`. Loki has no healthcheck, so this checks it from a temporary container on the `internal` network. |
| `test-db` | After changing `db/` | `tests/db-isolation.sh`: logs in as each service's database roles and checks they reach only their own database, with the right rights. |
| `test-keycloak` | After changing Keycloak settings | `tests/keycloak-smoke.sh`: creates a test realm, restarts Keycloak and checks the realm is still there (Keycloak stores its data in postgres). |
| `test-keycloak-config` | After changing realm files | `tests/keycloak-config.sh`: runs `kc-apply` twice (both must succeed), then checks the `clingrove` realm, its signing keys and the token issuer address. |
| `test-mailpit` | After changing email settings | `tests/mailpit.sh`: asks Keycloak to send a password-reset email to `doctor.a@dev.local` and waits for it in Mailpit. |
| `test-apps` | After `up-apps` | `tests/apps-smoke.sh`: gets a token for `doctor.a@dev.local`, calls the gateway, and checks echo-stub answers through it (and isn't reachable directly). |
| `test-ide` | After `up-ide` | `tests/ide-smoke.sh`: checks IDE mode is wired as [Services in your IDE](../running/ide.md#checking-it-make-test-ide) says: the gateway's addresses come from `config/ide-services.txt`, no container for the IDE services or the web apps, a running container for the others (a service in neither `IDE=` nor `APPS_SERVICES` is skipped), `make ide-env` shows no secret value (it reports only the file name) and its paths exist, and the admin route answers (2xx, 401 or 403 when tenant-admin runs, 503 when it isn't started). Outside IDE mode it stops with "the stack is not in IDE mode". |

## Production stack on a local Swarm

The production stack with the released images on a single-node Docker Swarm on this laptop
(CLG-253). The dev stack must be down. Details, addresses and the browser checklist:
[Local Swarm run](../production/local-run.md). The published ports are open to your network:
made-up data only.

| Shortcut | When | What it does |
|---|---|---|
| `stack-check` | Before you push a change to `stack/` | See [Helper shortcuts](#helper-shortcuts). Also in `make ci` and CI. |
| `secrets-test-swarm` | After a change to `scripts/stack/create-secrets.sh` | `scripts/stack/test-create-secrets.sh --swarm`: the offline tests plus full runs of `create-secrets.sh` with the environment `test` on this machine's single-node Swarm (age on PATH, local stack stopped). Removes only the secrets labelled `clingrove.env=test`. See [Secrets on a server](../production/secrets.md). |
| `stack-up-local` | To run the production stack locally | `scripts/stack/up-local.sh`: checks (dev stack down, ports 8080, 8180, 3000, 8025 free, secrets, local daemon, single node), pulls the images, starts a single-node Swarm if needed, creates the missing Docker secrets (label `clingrove.env=local`), deploys stack `clingrove` from `stack.yml` + `stack.local.yml`, waits up to 15 minutes, then applies tenant-admin's admin permissions. Safe to run again. |
| `stack-smoke-local` | After `stack-up-local` | `scripts/stack/smoke-local.sh`: service token (`smoke-s2s.sh --stack`), HTML on the three hosts, `config.json`, CSP and no HSTS, 401 and 404 routes, logs in Loki through Grafana. PASS or FAIL per check. |
| `stack-super-user-local` | After `stack-up-local`, once | `scripts/stack/create-super-user-local.sh`: creates `super.local@example.test` (SUPER_USER, no org_id, password from `secrets/kc_dev_user_password`). Changes nothing when it exists. |
| `stack-down-local` | When you are done | Removes the stack and the Docker secrets with label `clingrove.env=local`. Keeps the volumes and the Swarm. |
| `stack-reset-local` | To start the local stack from empty | **Destructive.** `stack-down-local`, then deletes the `clingrove_stack_*` volumes. Asks you to type `yes` (`RESET_CONFIRM=yes` skips it). |
| `stack-db-check` | After a first deploy, after a change in `db/` is deployed, or when a service cannot log in to its database | `scripts/stack/db-check.sh`, read-only: one line, OK or MISSING, per database, role and extension the bootstrap creates; also that PUBLIC cannot connect and that `_app` and `_platform` roles are not superuser and have no BYPASSRLS (else WRONG). Fails if anything is not OK. Works on any stack `clingrove` the Docker context points to. See [Database on the stack](../production/database.md). |
| `stack-db-bootstrap` | When `stack-db-check` fails, or after a deploy that adds a service, role or extension | `scripts/stack/db-bootstrap.sh`: runs `db/bootstrap.sh` again in the stack's postgres container. Creates what is missing and changes no data, but sets every role password again from the mounted secrets. Works on any stack `clingrove`, also production. |
| `stack-mail-staging` | To read the emails of staging | `scripts/stack/mail-staging.sh`: opens an SSH tunnel, so that `http://localhost:8025` shows the Mailpit of staging. Needs `STAGING_SSH=<ssh target>`; `MAIL_PORT=` if 8025 is taken. Ctrl+C closes it. See [Emails on staging](../production/staging-mail.md). |
| `deploy-staging` | To put a tagged version on staging | `scripts/stack/deploy.sh staging X.Y.Z`: needs `VERSION=X.Y.Z` (a tag on GitHub, without the v) and `STAGING_SSH=<ssh target>`. Checks the settings and the tagged files, sends them to the server, deploys there, waits, and goes back to the last version that worked if it fails. `DEPLOY_WAIT_SECONDS=` (900) changes how long the services may take. See [Deploying to staging](../production/deploy.md). |
| `stack-keycloak-permissions` | After a first deploy by hand, and after a deploy with a new clingrove-keycloak version | `scripts/stack/keycloak-permissions.sh`: waits for Keycloak and `keycloak-config`, then runs `apply-admin-permissions.sh` of clingrove-keycloak in a one-off service on the network `internal`. Path: `KC_PERMISSIONS_SCRIPT=`, by default in `CLINGROVE_KEYCLOAK_DIR`. Safe to run again. Works on any stack `clingrove`, also production. See [Keycloak setup](../production/keycloak-setup.md). |
| `stack-super-user` | To create a Super User on a server | `scripts/stack/create-super-user.sh`: needs `SU_EMAIL=`, `SU_FIRST=` and `SU_LAST=`, and asks you to type the environment name. Keycloak emails a link to choose a password and set up the authenticator. An existing user is never changed. `SU_EMAIL=` with `SU_RESEND=1` sends a new link if the setup is not finished. See [Keycloak setup](../production/keycloak-setup.md). |

## Settings

Some shortcuts read a setting. To change it, add `NAME=value` after the command, e.g.
`make up-apps APPS_SERVICES="gateway echo-stub"`, or set it in your environment.

| Setting | Default | Change it when |
|---|---|---|
| `CLINGROVE_KEYCLOAK_DIR` | `../clingrove-keycloak` | That repo is cloned somewhere else |
| `CLINGROVE_GATEWAY_DIR` | `../clingrove-api-gateway` | Same, for the gateway repo |
| `CLINGROVE_TENANT_ADMIN_DIR` | `../clingrove-tenant-admin` | Same, for the tenant-admin repo |
| `TENANT_ADMIN_IMAGE` | empty: build from source | You want a published image instead of building one |
| `APPS_SERVICES` | `gateway echo-stub tenant-admin web-clinic web-platform` | You want to start fewer apps |
| `IDE` | empty | `make up-ide`: the services that run in your IDE, names from `config/ide-services.txt`, e.g. `IDE="tenant-admin"` |
| `s` | empty: all services | `make logs` should show one service only. Required by `make ide-env` |
| `RESET_CONFIRM` | empty: ask | `yes` skips the question in `make reset` and `make stack-reset-local` (used in CI) |
| `STACK_WAIT_SECONDS` | `900` | `make stack-up-local` should wait longer or shorter for the services |
| `CLINGROVE_ENV` | `dev` | Read by `compose.yml`: which realm files to load |
| `COMPOSE` | `docker compose` | You need a different Compose command, e.g. another compose file: `COMPOSE="docker compose -f my-compose.yml --project-directory ."` |

## Which shortcuts run which

What `make up-apps` runs, in order. Read top to bottom. Indented lines are shortcuts that a shortcut runs first.

```text
make up-apps
├── check-gateway-repo        is ../clingrove-api-gateway there?
├── check-tenant-admin-repo   is ../clingrove-tenant-admin there?
├── up
│   ├── rabbit-definitions
│   │   ├── check-secrets     do all secret files exist?
│   │   └── build the RabbitMQ users file
│   ├── check-keycloak-repo   is ../clingrove-keycloak there?
│   ├── docker compose up     postgres, rabbitmq, keycloak, mailpit
│   └── kc-apply              load the realm into Keycloak
└── build the jars and images, then docker compose up gateway, echo-stub, tenant-admin
```

Other chains:

| Shortcut | Runs first | Then |
|---|---|---|
| `up-obs` | `rabbit-definitions`, `check-keycloak-repo` | starts the core stack plus Loki, Alloy, Grafana, then `kc-apply` |
| `up-ide` | checks `IDE=`, removes the containers that move to your IDE | `up-apps` for the rest, with the gateway's IDE-mode settings |
| `kc-apply` | `check-secrets`, `check-keycloak-repo` | runs the one-shot `keycloak-config` |
| `ci` | `init`, `config`, `lint`, `stack-check`, `secrets-test`, `gitleaks` | nothing else |
| `stack-reset-local` | asks `yes` | `stack-down-local`, then deletes the `clingrove_stack_*` volumes |
| `test` | `test-db`, `test-keycloak`, `test-keycloak-config`, `test-mailpit` | nothing else |
