# Production stack (Docker Swarm)

`stack/stack.yml` is the production stack file (HLD-001 §11), deployed with
`docker stack deploy`. This first part (CLG-249) holds data and identity: postgres, rabbitmq,
keycloak and keycloak-config. The apps, the gateway and the web apps come in later tasks.
`compose.yml` stays the dev stack and is not used by Swarm.

## Files

| File | What it is |
|---|---|
| `stack/stack.yml` | The stack: services, networks, configs, external secrets, volumes. No published ports. |
| `stack/env/local.env` | Settings for a local Swarm: the dev stack's `*.localhost` host names, URLs and ports. Committed. |
| `stack/env/staging.env.example` | Template for staging (`https://` placeholders). Copy to `stack/env/staging.env` (gitignored) and fill in. |
| `stack/env/production.env.example` | Template for production, same as staging. Copy to `stack/env/production.env` (gitignored). |
| `deploy/images.env` | Released Clingrove images pinned by digest (`scripts/release/pin-images.sh`). Gives `KEYCLOAK_IMAGE` and `KEYCLOAK_CONFIG_IMAGE`. |
| `scripts/stack/config-hashes.sh` | Prints `CONFIG_HASH_*=<hash>` for every file used as a Swarm config (see [Config hashes](#config-hashes)). |
| `stack/stack.local.yml` | Not created yet (later task): publishes the local ports 8080 and 8180. |

The env files hold no secrets and no real host names. Paths in `stack.yml` are relative to
`stack/` (`../db/bootstrap.sh`).

## Loading the variables

`docker stack deploy` reads no env file: the variables must be in the shell. Load three sources:
the env file, the image pins and the config hashes.

```bash
scripts/stack/config-hashes.sh > generated/stack-config-hashes.env   # generated/ is gitignored
set -a
. stack/env/local.env            # or stack/env/staging.env, stack/env/production.env
. deploy/images.env
. generated/stack-config-hashes.env
set +a

docker compose -f stack/stack.yml config -q      # check the file and the variables
docker stack deploy -c stack/stack.yml clingrove # on a Swarm manager, secrets created first
```

Every required variable is written `${VAR:?message}`: a missing one stops `config` and
`deploy` with that message instead of deploying an empty value.

Docker Compose before 2.17 takes only one `--env-file` (the last one wins). To check without
touching the shell, join the three files into one first:

```bash
cat stack/env/local.env deploy/images.env generated/stack-config-hashes.env | tr -d '\r' > /tmp/stack.env
docker compose --env-file /tmp/stack.env -f stack/stack.yml config -q
```

## Environment variables

From `stack/env/<env>.env`:

| Variable | Required | Used by | Meaning |
|---|---|---|---|
| `CLINGROVE_ENV` | yes | keycloak-config | `local`, `staging` or `production`. Never `dev`: the image has realm/base only, and any value other than `dev` imports base only. |
| `APP_HOST` | not yet | later tasks (gateway, proxy) | Clinic app host name, no scheme. |
| `PLATFORM_HOST` | not yet | later tasks | Platform app host name, no scheme. |
| `INTAKE_HOST` | not yet | later tasks | Patient intake host name, no scheme. |
| `APP_URL` | yes | keycloak-config | Full URL of the clinic app; realm redirect URIs (`CLINGROVE_WEB_BASE_URL`). |
| `PLATFORM_URL` | yes | keycloak-config | Full URL of the platform app (`CLINGROVE_PLATFORM_BASE_URL`). |
| `INTAKE_URL` | not yet | later tasks (patient) | Full URL of patient intake. |
| `AUTH_URL` | yes | keycloak | Keycloak's public address, `KC_HOSTNAME`: the issuer of every token. |
| `SMTP_HOST` | yes | keycloak-config | Realm SMTP host (`KC_SMTP_HOST`). Placeholder until real SMTP is chosen (D-05). |
| `SMTP_PORT` | yes | keycloak-config | `KC_SMTP_PORT`. |
| `SMTP_FROM` | yes | keycloak-config | `KC_SMTP_FROM`. |
| `SMTP_FROM_NAME` | no (`Clingrove`) | keycloak-config | `KC_SMTP_FROM_NAME`. |
| `SMTP_STARTTLS` | no (`true`) | keycloak-config | `KC_SMTP_STARTTLS`. |
| `SMTP_AUTH` | no (`false`) | keycloak-config | `KC_SMTP_AUTH`. With `true` the SMTP password still needs a secret and an entrypoint change (not done yet). |
| `SMTP_USER` | no (empty) | keycloak-config | `KC_SMTP_USER`. |
| `POSTGRES_MEMORY_LIMIT` | no (`1g`) | postgres | Memory limit. |
| `RABBITMQ_MEMORY_LIMIT` | no (`512m`) | rabbitmq | Memory limit. |
| `KEYCLOAK_MEMORY_LIMIT` | no (`1g`) | keycloak | Memory limit. |
| `KEYCLOAK_CONFIG_MEMORY_LIMIT` | no (`512m`) | keycloak-config | Memory limit. |
| `KC_CONFIG_WAIT_TIMEOUT` | no (`300s`) | keycloak-config | How long config-cli waits for Keycloak before it gives up. |

Local values: `app.localhost`, `platform.localhost`, `intake.localhost`, URLs
`http://<host>:8080` (as the dev gateway) and `AUTH_URL=http://127.0.0.1:8180` (as dev Keycloak).

From `deploy/images.env`: `KEYCLOAK_IMAGE`, `KEYCLOAK_CONFIG_IMAGE` (required; the other image
variables are for later tasks).

From `scripts/stack/config-hashes.sh`: `CONFIG_HASH_DB_BOOTSTRAP`, `CONFIG_HASH_DB_SERVICES`,
`CONFIG_HASH_DB_EXTENSIONS`, `CONFIG_HASH_DB_EXTRA_ROLES`, `CONFIG_HASH_DB_INITDB`,
`CONFIG_HASH_RABBITMQ_CONF` (all required).

## Services

| Service | Image | Networks | Memory | Restart |
|---|---|---|---|---|
| postgres | `postgres:18.7` (as compose) | internal | 1g | any, 5s delay |
| rabbitmq | `rabbitmq:4.4.1-management` (as compose) | internal | 512m | any, 5s delay |
| keycloak | `${KEYCLOAK_IMAGE}`, `start --optimized` | edge, internal | 1g | any, 10s delay |
| keycloak-config | `${KEYCLOAK_CONFIG_IMAGE}` | internal | 512m | on-failure, 10s delay, max 3 attempts |

- **postgres**: same command and volume (`clingrove_pgdata`) as compose. `db/bootstrap.sh` and
  its lists are configs at the compose paths (`/clingrove-db/...`,
  `/docker-entrypoint-initdb.d/10-bootstrap.sh`), scripts mode 0555. `SECRETS_DIR=/run/secrets`:
  the bootstrap reads each role password from `/run/secrets/db_<role>`. The initdb script runs
  only on an empty volume; to re-run the bootstrap, exec `/clingrove-db/bootstrap.sh` in the task.
- **rabbitmq**: fixed hostname `rabbitmq` (node name `rabbit@rabbitmq`, so the volume
  `clingrove_rabbitmq` is reused). `rabbitmq.conf` is a config; the rendered definitions are the
  secret `rabbitmq_definitions` at `/etc/rabbitmq/definitions.json` (they hold password hashes).
- **keycloak**: the clingrove-keycloak image has the theme, `KC_DB=postgres` and health built
  in, and an entrypoint that reads `db_keycloak` and `kc_admin`. DB settings as compose.
  `KC_HOSTNAME=${AUTH_URL}`, `KC_PROXY_HEADERS=xforwarded` (TLS ends at the proxy),
  `KC_HTTP_ENABLED=true`, `KC_HOSTNAME_BACKCHANNEL_DYNAMIC=true` (services call
  `http://keycloak:8080`). Swarm has no `depends_on`: until postgres answers, Keycloak exits
  and is restarted.
- **keycloak-config**: realm/base only, baked into the image (no dev users or dev clients).
  It runs once: exit 0 ends it (`docker service ls` shows 0/1), a failure is retried at most
  3 times. Before importing it waits for Keycloak with config-cli's own availability check
  (`KEYCLOAK_AVAILABILITYCHECK_ENABLED`, `KEYCLOAK_AVAILABILITYCHECK_TIMEOUT`). It runs again
  only when its service spec changes (a new image or setting); to force a run:
  `docker service update --force clingrove_keycloak-config`.

No Mailpit: SMTP comes from the env file. The compose healthchecks are kept.

## Networks

| Network | Driver | Members | Notes |
|---|---|---|---|
| `edge` | overlay | keycloak | Side a proxy or the outside reaches. |
| `internal` | overlay, `internal: true` | postgres, rabbitmq, keycloak, keycloak-config | No route out of the cluster. |

No port is published. `stack/stack.local.yml` (later task) adds 8080 and 8180 for a local Swarm.

## Secrets

All are `external: true`: create them on a manager before the first deploy, for example
`docker secret create db_keycloak secrets/db_keycloak` (a file, never a value on the command
line). The stack never creates them. Values: as in `secrets.manifest` / `make init`.

| Secret | Service | Holds |
|---|---|---|
| `postgres_password` | postgres | Superuser password (`POSTGRES_PASSWORD_FILE`). |
| `db_keycloak` | postgres, keycloak | Keycloak's database login. |
| `db_<svc>_owner`, `db_<svc>_app`, `db_<svc>_platform` | postgres | Role passwords, for every key in `db/services.txt`: tenant_admin, patient, scheduling, clinical, billing, document, notification, audit, reporting (27 secrets). |
| `db_tenant_admin_registry` | postgres | Extra role from `db/extra-roles.txt`. |
| `rabbitmq_definitions` | rabbitmq | Rendered definitions JSON (users with password hashes, vhost, permissions). Create from `make rabbit-definitions` output, `generated/rabbitmq-definitions.json`, rendered from that environment's secrets. |
| `kc_admin` | keycloak, keycloak-config | Bootstrap admin `kcadmin`. |
| `kc_tenant_admin_client_secret` | keycloak-config | tenant-admin client secret. |
| `kc_patient_client_secret` | keycloak-config | patient-service client secret. |

Not used here: `kc_dev_user_password` (no dev users), `grafana_admin` and the app secrets
(later tasks). When `db/services.txt` or `db/extra-roles.txt` gains a line, add the
`db_*` secrets to both the top-level `secrets:` and the postgres service.

## Config hashes

A Swarm config cannot be changed in place, and `docker stack deploy` fails if a config of the
same name holds different content. So each config name carries a hash of its file:

```yaml
db_bootstrap:
  name: clingrove_db_bootstrap_${CONFIG_HASH_DB_BOOTSTRAP}
  file: ../db/bootstrap.sh
```

`scripts/stack/config-hashes.sh` prints one `CONFIG_HASH_<NAME>=<first 12 hex of sha256>`
per file (`--export` adds `export ` for `eval`). When a file changes, its hash and so the
config name change: the next deploy creates the new config and rolls the services that use it.
Old configs stay until removed (`docker config rm <name>`; one still in use cannot be removed).

Files used as configs must have LF line endings (they run in Linux containers; a CRLF also
changes the hash). `.gitattributes` keeps them LF on checkout; the script stops with exit 1
on a file with CRLF. Configs: `db/bootstrap.sh`, `db/services.txt`, `db/extensions.txt`,
`db/extra-roles.txt`, `db/initdb/10-bootstrap.sh`, `config/rabbitmq/rabbitmq.conf`. A new
config needs a line in the script and a `CONFIG_HASH_*` variable in `stack.yml`.

## Validation

- `docker compose -f stack/stack.yml config -q` with the three sources loaded.
- `docker stack config -c stack/stack.yml` (Docker 25+ only) checks it with Swarm's own loader.
- `make lint` runs yamllint on `stack/`.

## Open decisions

- **One postgres inside Swarm vs primary and replica outside it.** This stack runs a single
  postgres as a Swarm service with a named volume, the same as the dev stack. HLD-001 §11 shows
  a primary and a replica outside Swarm. To decide: keep postgres in the stack (simple, one
  node holds the volume, needs a placement constraint once there are several nodes) or move
  it out (managed or VM-based primary and replica; the stack then drops the postgres service,
  and the bootstrap runs against the external server). Until then, a multi-node Swarm needs a
  placement constraint for postgres and rabbitmq so their volumes stay on one node.
