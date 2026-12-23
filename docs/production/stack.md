# Production stack (Docker Swarm)

`stack/stack.yml` is the production stack file (HLD-001 §11), deployed with
`docker stack deploy`. It holds data and identity (CLG-249: postgres, rabbitmq, keycloak,
keycloak-config) and the services and gateway (CLG-250: tenant-admin, patient, clingrove-ocr,
gateway), the web apps (CLG-251: web-clinic, web-platform, web-intake) and observability
(CLG-252: loki, alloy, grafana).
`compose.yml` stays the dev stack and is not used by Swarm.

In staging and production, Caddy with HTTPS runs in front of it (CLG-257): see
[Reverse proxy](proxy.md).

On staging, Mailpit catches every email instead of sending it: see
[Emails on staging](staging-mail.md).

Staging is deployed with one command, `make deploy-staging`: see [Deploying to staging](deploy.md).

After a deploy by hand, Keycloak needs two more steps, tenant-admin's permissions and the first Super
User: see [Keycloak setup](keycloak-setup.md).

## Files

| File | What it is |
|---|---|
| `stack/stack.yml` | The stack: services, networks, configs, external secrets, volumes. No published ports. |
| `stack/env/local-https.env` | Settings for the local [HTTPS run](local-run.md#https-run) behind Caddy: hosts under `tls.localhost`. Committed. |
| `stack/env/local.env` | Settings for a local Swarm: the dev stack's `*.localhost` host names, URLs and ports. Committed. |
| `stack/env/staging.env.example` | Template for staging (`https://` placeholders). Copy to `stack/env/staging.env` (gitignored) and fill in. |
| `stack/env/production.env.example` | Template for production, same as staging. Copy to `stack/env/production.env` (gitignored). |
| `deploy/images.env` | Released Clingrove images pinned by digest (`scripts/release/pin-images.sh`). Gives `KEYCLOAK_IMAGE`, `KEYCLOAK_CONFIG_IMAGE`, `TENANT_ADMIN_IMAGE`, `PATIENT_IMAGE`, `OCR_IMAGE`, `GATEWAY_IMAGE`, `WEB_CLINIC_IMAGE`, `WEB_PLATFORM_IMAGE` and `WEB_INTAKE_IMAGE`. |
| `stack/web/clinic.config.json.tmpl`, `stack/web/platform.config.json.tmpl` | Templates of the clinic and platform apps' `assets/config.json` (same keys as the dev files in clingrove-web). Placeholders `${AUTH_URL}`, `${APP_URL}`, `${PLATFORM_URL}`. Committed, LF. |
| `scripts/stack/render-web-config.sh <env>` | Fills the templates from `stack/env/<env>.env` into `generated/web/clinic.config.json` and `generated/web/platform.config.json` (see [Web runtime config](#web-runtime-config)). |
| `scripts/stack/config-hashes.sh` | Prints `CONFIG_HASH_*=<hash>` for every file used as a Swarm config (see [Config hashes](#config-hashes)). |
| `stack/stack.local-https.yml` | Local [HTTPS run](local-run.md#https-run) only (CLG-258), merged over `stack.yml` and `stack.proxy.yml`: Mailpit and Grafana's port. |
| `stack/stack.local.yml` | Local Swarm only (CLG-253), merged over `stack.yml`: ports with `mode: host` (gateway 8080, Keycloak 8180, Grafana 3000, Mailpit 8025), Grafana also on `edge`, both networks `attachable: true`, and Mailpit. How to run it: [Local Swarm run](local-run.md). |
| `stack/stack.proxy.yml` | Staging and production (CLG-257), merged over `stack.yml`: Caddy on ports 80 and 443, a fixed subnet for `edge`, and the gateway and Keycloak trusting that subnet. See [Reverse proxy](proxy.md). |
| `stack/stack.staging.yml` | Staging only, merged over `stack.yml` and `stack.proxy.yml`: Mailpit, without a published port, and 0 tasks for Loki, Alloy and Grafana. See [Emails on staging](staging-mail.md). |
| `scripts/stack/deploy.sh`, `scripts/stack/deploy-remote.sh` | `make deploy-staging`: the laptop side and the server side of a staging deploy. See [Deploying to staging](deploy.md). |
| `scripts/stack/mail-staging.sh` | `make stack-mail-staging`: opens the staging Mailpit on your laptop through an SSH tunnel. |
| `config/caddy/Caddyfile` | Caddy's configuration, a Swarm config of `stack.proxy.yml`. |
| `scripts/stack/check.sh` | `make stack-check`: checks the stack files without secrets or a daemon (see [Validation](#validation)). |
| `scripts/stack/create-secrets.sh <env>` | Creates the Docker secrets of a staging or production Swarm with new values and an encrypted copy: [Secrets on a server](secrets.md). |
| `scripts/stack/restore-secrets.sh <env>` | Creates them again from the encrypted copies: [Restoring the secrets](secrets.md#restoring-the-secrets). |
| `scripts/stack/db-check.sh`, `scripts/stack/db-bootstrap.sh` | `make stack-db-check` and `make stack-db-bootstrap`: check and repair the databases and roles: [Database on the stack](database.md). |
| `scripts/stack/keycloak-permissions.sh`, `scripts/stack/create-super-user.sh` | `make stack-keycloak-permissions` and `make stack-super-user`: finish the Keycloak setup after a deploy, from inside the network `internal`: [Keycloak setup](keycloak-setup.md). |

The env files hold no secrets and no real host names. Paths in `stack.yml` are relative to
`stack/` (`../db/bootstrap.sh`).

## Loading the variables

`docker stack deploy` reads no env file: the variables must be in the shell. First render the
web runtime config, then hash the configs, then load three sources: the env file, the image
pins and the config hashes. Use the same `<env>` (`local`, `staging` or `production`) in every
step: the hashes are taken from the rendered files, so rendering one environment and loading
another deploys the wrong URLs without any error.

```bash
scripts/stack/render-web-config.sh local                             # 1. generated/web/*.config.json
scripts/stack/config-hashes.sh > generated/stack-config-hashes.env   # 2. generated/ is gitignored
set -a
. stack/env/local.env            # 3. the same <env>: stack/env/staging.env, stack/env/production.env
. deploy/images.env
. generated/stack-config-hashes.env
set +a

docker compose -f stack/stack.yml config -q      # check the file and the variables
docker stack deploy -c stack/stack.yml clingrove # on a Swarm manager, secrets created first
```

Staging and production add `-f` / `-c stack/stack.proxy.yml` to the last two commands:
[Deploying with the proxy](proxy.md#deploying-with-the-proxy). Staging also adds
`stack/stack.staging.yml` after it: [Emails on staging](staging-mail.md).

Every required variable is written `${VAR:?message}`: a missing one stops `config` and
`deploy` with that message instead of deploying an empty value. The message must not contain
a hyphen: `docker stack deploy` before Docker 23 splits `${VAR:?a-b}` at the hyphen, reads it as
a default and deploys the message as the value (seen with Docker 20.10 on CLG-253).
`make stack-check` fails on such a message.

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
| `CLINGROVE_ENV` | yes | keycloak-config, alloy | `local`, `staging` or `production`. Never `dev`: the image has realm/base only, and any value other than `dev` imports base only. Alloy puts it on every log line as the `env` label. |
| `APP_HOST` | yes | gateway | Clinic app host name, no scheme (`GATEWAY_HOST_APP`). |
| `PLATFORM_HOST` | yes | gateway | Platform app host name, no scheme (`GATEWAY_HOST_PLATFORM`). |
| `INTAKE_HOST` | yes | gateway | Patient intake host name, no scheme (`GATEWAY_HOST_INTAKE`). |
| `APP_URL` | yes | keycloak-config, web-clinic config | Full URL of the clinic app; realm redirect URIs (`CLINGROVE_WEB_BASE_URL`) and the clinic `redirectUrl` / `postLogoutRedirectUri`. |
| `PLATFORM_URL` | yes | keycloak-config, web-platform config | Full URL of the platform app (`CLINGROVE_PLATFORM_BASE_URL`) and the platform `redirectUrl` / `postLogoutRedirectUri`. |
| `INTAKE_URL` | yes | patient | Full URL of patient intake (`CLINGROVE_INTAKE_BASE_URL`). |
| `AUTH_URL` | yes | keycloak, tenant-admin, patient, clingrove-ocr, gateway, web configs | Keycloak's public address, `KC_HOSTNAME`: the issuer of every token. The services check it as `KC_ISSUER_URI=${AUTH_URL}/realms/clingrove`; the gateway also allows it in its Content-Security-Policy (`CSP_AUTH_ORIGIN`), without which browsers block login outside the laptop. The web apps' `authority` is `${AUTH_URL}/realms/clingrove`. |
| `HSTS_ENABLED` | yes | gateway | `CLINGROVE_GATEWAY_HSTS_ENABLED`. `false` locally (no TLS), `true` in production. Staging: `true` only with `TLS_MODE=letsencrypt`. |
| `PLATFORM_ALLOWED_CIDRS` | yes, non-empty | gateway | Networks allowed on the platform host. Local: loopback plus Docker ranges. Staging/production: the real admin networks only, never Docker ranges (the example `192.0.2.0/24` is a placeholder). |
| `PLATFORM_TRUSTED_PROXIES` | yes, non-empty | gateway | Proxies whose `X-Forwarded-For` the gateway trusts, for the platform allow-list and the rate limits. Staging/production: the same value as `EDGE_SUBNET`. Local: `127.0.0.1/32` (no proxy). |
| `AUTH_HOST`, `TLS_MODE`, `ACME_EMAIL`, `KEYCLOAK_ADMIN_CIDRS`, `EDGE_SUBNET` | with `stack.proxy.yml` | caddy, gateway, keycloak | See [Reverse proxy: Variables](proxy.md#variables). |
| `SMTP_HOST` | yes | keycloak-config | Realm SMTP host (`KC_SMTP_HOST`). Staging: `mailpit` ([Emails on staging](staging-mail.md)). Production: a placeholder until real SMTP is chosen (D-05), never Mailpit. |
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
| `TENANT_ADMIN_MEMORY_LIMIT` | no (`1g`) | tenant-admin | Memory limit. |
| `PATIENT_MEMORY_LIMIT` | no (`1g`) | patient | Memory limit. |
| `OCR_MEMORY_LIMIT` | no (`2g`) | clingrove-ocr | Memory limit. |
| `GATEWAY_MEMORY_LIMIT` | no (`512m`) | gateway | Memory limit. |
| `WEB_CLINIC_MEMORY_LIMIT` | no (`128m`) | web-clinic | Memory limit. |
| `WEB_PLATFORM_MEMORY_LIMIT` | no (`128m`) | web-platform | Memory limit. |
| `WEB_INTAKE_MEMORY_LIMIT` | no (`128m`) | web-intake | Memory limit. |
| `LOKI_MEMORY_LIMIT` | no (`512m`) | loki | Memory limit. |
| `ALLOY_MEMORY_LIMIT` | no (`256m`) | alloy | Memory limit, per node (one task on every node). |
| `GRAFANA_MEMORY_LIMIT` | no (`512m`) | grafana | Memory limit. |
| `CADDY_MEMORY_LIMIT` | no (`128m`) | caddy (`stack.proxy.yml`) | Memory limit. |
| `KC_CONFIG_WAIT_TIMEOUT` | no (`300s`) | keycloak-config | How long config-cli waits for Keycloak before it gives up. |

Local values: `app.localhost`, `platform.localhost`, `intake.localhost`, URLs
`http://<host>:8080` (as the dev gateway) and `AUTH_URL=http://127.0.0.1:8180` (as dev Keycloak).

From `deploy/images.env`: `KEYCLOAK_IMAGE`, `KEYCLOAK_CONFIG_IMAGE`, `TENANT_ADMIN_IMAGE`,
`PATIENT_IMAGE`, `OCR_IMAGE`, `GATEWAY_IMAGE`, `WEB_CLINIC_IMAGE`, `WEB_PLATFORM_IMAGE`,
`WEB_INTAKE_IMAGE` (all required). The web images are the released clingrove-web images
(`ghcr.io/clingrove/clingrove-web-<app>`, pinned by digest), the same image for every
environment: only the mounted `assets/config.json` differs.

The gateway's rate-limit and upstream response-timeout variables are not set: the image
defaults are the production values.

From `scripts/stack/config-hashes.sh`: `CONFIG_HASH_DB_BOOTSTRAP`, `CONFIG_HASH_DB_SERVICES`,
`CONFIG_HASH_DB_EXTENSIONS`, `CONFIG_HASH_DB_EXTRA_ROLES`, `CONFIG_HASH_DB_INITDB`,
`CONFIG_HASH_RABBITMQ_CONF`, `CONFIG_HASH_WEB_CLINIC_CONFIG`, `CONFIG_HASH_WEB_PLATFORM_CONFIG`,
`CONFIG_HASH_LOKI_CONFIG`, `CONFIG_HASH_ALLOY_CONFIG`, `CONFIG_HASH_GRAFANA_DATASOURCE`,
`CONFIG_HASH_GRAFANA_DASHBOARDS`, `CONFIG_HASH_GRAFANA_DASHBOARD_LOGS` (all required) and, for `stack.proxy.yml`,
`CONFIG_HASH_CADDYFILE`.

`APP_URL`, `PLATFORM_URL` and `AUTH_URL` reach the web apps only through
`scripts/stack/render-web-config.sh`, which reads them from the env file itself (never from
the shell). Each must be `http(s)://host[:port]` with no path and no trailing slash. The script also stops
if `AUTH_HOST` is set and is not the host of `AUTH_URL`.

## Services

| Service | Image | Networks | Memory | Restart |
|---|---|---|---|---|
| postgres | `postgres:18.7` (as compose) | internal | 1g | any, 5s delay |
| rabbitmq | `rabbitmq:4.4.1-management` (as compose) | internal | 512m | any, 5s delay |
| keycloak | `${KEYCLOAK_IMAGE}`, `start --optimized` | edge, internal | 1g | any, 10s delay |
| keycloak-config | `${KEYCLOAK_CONFIG_IMAGE}` | internal | 512m | on-failure, 10s delay, max 3 attempts |
| tenant-admin | `${TENANT_ADMIN_IMAGE}` | internal | 1g | any, 10s delay |
| patient | `${PATIENT_IMAGE}` | internal | 1g | any, 10s delay |
| clingrove-ocr | `${OCR_IMAGE}` | internal | 2g | any, 10s delay |
| gateway | `${GATEWAY_IMAGE}` | edge, internal | 512m | any, 10s delay |
| mailpit (`stack.staging.yml` only) | `axllent/mailpit:v1.34.0`, pinned by digest | internal, mail_view | 128m | any, 5s delay |
| caddy (`stack.proxy.yml` only) | `caddy:2.11.9`, pinned by digest | edge | 128m | any, 10s delay |
| web-clinic | `${WEB_CLINIC_IMAGE}` | internal | 128m | any, 10s delay |
| web-platform | `${WEB_PLATFORM_IMAGE}` | internal | 128m | any, 10s delay |
| web-intake | `${WEB_INTAKE_IMAGE}` | internal | 128m | any, 10s delay |
| loki | `grafana/loki:3.7.11` (as compose) | internal | 512m | any, 10s delay |
| alloy | `grafana/alloy:v1.22.0` (as compose), global: one task per node | internal | 256m | any, 10s delay |
| grafana | `grafana/grafana:13.3.2` (as compose) | internal | 512m | any, 10s delay |

- **postgres**: same command as compose, own volume `clingrove_stack_pgdata` (never the dev
  `clingrove_pgdata`). `db/bootstrap.sh` and
  its lists are configs at the compose paths (`/clingrove-db/...`,
  `/docker-entrypoint-initdb.d/10-bootstrap.sh`), scripts mode 0555. `SECRETS_DIR=/run/secrets`:
  the bootstrap reads each role password from `/run/secrets/db_<role>`. The initdb script runs
  only on an empty volume. Check and re-run it with `make stack-db-check` and
  `make stack-db-bootstrap`: [Database on the stack](database.md).
- **rabbitmq**: fixed hostname `rabbitmq` (node name `rabbit@rabbitmq`, so the volume
  `clingrove_stack_rabbitmq` is reused). `rabbitmq.conf` is a config; the rendered definitions are the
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
  tenant-admin's admin permissions are not part of the import: `make stack-keycloak-permissions`
  sets them afterwards ([Keycloak setup](keycloak-setup.md)).

- **tenant-admin, patient, clingrove-ocr, gateway, web apps**: one replica each; updates are
  `stop-first` with `failure_action: rollback`. The services and gateway share the Keycloak block of compose.yml
  (`x-keycloak-env`): `KC_ISSUER_URI=${AUTH_URL}/realms/clingrove` (the public issuer, checked
  on every token, never relaxed); `KC_JWK_SET_URI` and `KC_TOKEN_URI` call
  `http://keycloak:8080` directly. No `depends_on`: a service that starts before postgres,
  rabbitmq or Keycloak answer exits and is restarted.
- **tenant-admin**: environment and secrets as compose.
- **patient**: as compose, except `CLINGROVE_INTAKE_BASE_URL=${INTAKE_URL}`. OCR at
  `http://clingrove-ocr:8080`.
- **clingrove-ocr**: `read_only: true` and `/tmp` as a tmpfs volume, nothing else: ID card
  images must never reach a disk. Not routed by the gateway; only patient calls it. The
  released image has no curl or wget, so the healthcheck is the image's own (python, readiness
  must answer 200); compose.yml's curl check never passes with the released image (compose only
  marks it unhealthy, Swarm kills it).
- **gateway**: routes on `APP_HOST`, `PLATFORM_HOST` and `INTAKE_HOST`. Upstreams are fixed
  (`http://tenant-admin:8080`, `http://patient:8080`, `http://web-clinic:8080`,
  `http://web-platform:8080`, `http://web-intake:8080`), not overridable: the stack has no IDE
  mode. The healthcheck that compose leaves to the image is written out
  (`/actuator/health` on 8081, 15s interval, 60s start period).
- **web-clinic, web-platform, web-intake**: the clingrove-web nginx images (port 8080, non-root),
  reached only through the gateway. No ports, no secrets, `TZ=UTC`, healthcheck as web-clinic
  in compose (`wget --spider http://127.0.0.1:8080/`). web-clinic and web-platform get their
  `assets/config.json` as a config at `/usr/share/nginx/html/assets/config.json` (mode 0444),
  which replaces the dev file in the image. web-intake has no `config.json` (no login).

- **loki, alloy, grafana** (observability): same images and settings as compose, no ports,
  one replica each except alloy; updates `stop-first` with `failure_action: rollback`. Their
  files are configs (mode 0444) at the compose mount paths. How logs are collected and
  labelled: [Observability](../observability/README.md).
- On staging these three have 0 tasks (`stack.staging.yml`): the server is too small. There, `docker service logs` shows the logs.
- **loki**: command as compose (`-config.file=/etc/loki/loki.yaml -target=all`), config
  `loki_config` at `/etc/loki/loki.yaml`, volume `clingrove_stack_loki` at `/loki`. No
  healthcheck: the image has no shell. Logs are kept 7 days (`retention_period: 168h`).
- **alloy**: `mode: global`, so every node runs one task that reads that node's containers.
  The only service that mounts `/var/run/docker.sock` (a read-only bind; socket access is
  root-equivalent on the node). Command as compose except
  `--server.http.listen-addr=127.0.0.1:12345` (UI reachable only inside the container) and
  `--disable-reporting`. `CLINGROVE_ENV` (required) becomes the `env` label.
  `config/alloy/config.alloy` is the same file as the dev stack: it keeps containers of compose
  project `clingrove` or stack namespace `clingrove`. No healthcheck, as compose.
- **grafana**: environment and healthcheck as compose, plus
  `GF_ANALYTICS_CHECK_FOR_UPDATES=false` and `GF_ANALYTICS_CHECK_FOR_PLUGIN_UPDATES=false`
  (internal has no route out). Configs: `grafana_datasource`
  (`/etc/grafana/provisioning/datasources/loki.yaml`), `grafana_dashboards`
  (`/etc/grafana/provisioning/dashboards/clingrove.yaml`) and `grafana_dashboard_logs`
  (`/etc/grafana/dashboards/logs-by-service.json`). Login `admin` with the password from the
  secret `grafana_admin`. Grafana reads that password **only when its volume
  (`clingrove_stack_grafana`) is empty**, at the first start; changing the secret later does
  not change the password.

No Mailpit in `stack.yml`: SMTP comes from the env file. `stack/stack.local.yml` adds Mailpit for
the local Swarm (`SMTP_HOST=mailpit` in `stack/env/local.env`), and `stack/stack.staging.yml` adds it
for staging ([Emails on staging](staging-mail.md)). The compose healthchecks are
kept, with longer start periods for postgres (180s), keycloak, tenant-admin and patient
(120s): Swarm kills a container that is still unhealthy after its start period, compose does not.

## Networks

| Network | Driver | Members | Notes |
|---|---|---|---|
| `edge` | overlay (fixed subnet `EDGE_SUBNET` with `stack.proxy.yml`) | keycloak, gateway, caddy (`stack.proxy.yml`) | Side a proxy or the outside reaches. |
| `internal` | overlay, `internal: true` | postgres, rabbitmq, keycloak, keycloak-config, tenant-admin, patient, clingrove-ocr, gateway, web-clinic, web-platform, web-intake, loki, alloy, grafana | No route out of the cluster. |
| `mail_view` (`stack.staging.yml`) | overlay | mailpit only | Gives the server itself an address of Mailpit, for the [SSH tunnel](staging-mail.md#how-the-tunnel-works). |

No port is published. `stack/stack.proxy.yml` adds 80 and 443 (caddy only) with `mode: host`.
`stack/stack.local.yml` adds 8080 (gateway), 8180 (Keycloak), 3000
(Grafana, which joins `edge` for it) and 8025 (Mailpit) with `mode: host`, and makes both
networks `attachable: true` for the smoke tests; it repeats the full network definitions so
`internal` stays `internal: true` (checked by `make stack-check`).

## Volumes

| Volume | Service | Holds |
|---|---|---|
| `clingrove_stack_pgdata` | postgres | Databases. |
| `clingrove_stack_rabbitmq` | rabbitmq | Broker state. |
| `clingrove_stack_loki` | loki | Stored logs (7 days). |
| `clingrove_stack_alloy` | alloy | Alloy's reading positions, one volume per node (global service). |
| `clingrove_stack_grafana` | grafana | Grafana's database (users, the admin password set at first start). |
| `clingrove_stack_caddy` | caddy (`stack.proxy.yml`) | Certificates, their private keys and the Let's Encrypt account ([Reverse proxy](proxy.md#where-certificates-are-stored)). |

Every volume has its own `clingrove_stack_*` name, never a dev one (`clingrove_pgdata`,
`clingrove_rabbitmq`, `clingrove_loki`, ...), so a local Swarm never opens the dev database or
shares data with the dev stack. `make stack-reset-local` deletes only `clingrove_stack_*`.

## Configs

| Config | Service | File | Path in the container |
|---|---|---|---|
| `db_bootstrap`, `db_services`, `db_extensions`, `db_extra_roles`, `db_initdb` | postgres | `db/...` | `/clingrove-db/...`, `/docker-entrypoint-initdb.d/10-bootstrap.sh` |
| `rabbitmq_conf` | rabbitmq | `config/rabbitmq/rabbitmq.conf` | `/etc/rabbitmq/rabbitmq.conf` |
| `web_clinic_config`, `web_platform_config` | web-clinic, web-platform | `generated/web/<app>.config.json` | `/usr/share/nginx/html/assets/config.json` |
| `loki_config` | loki | `config/loki/loki.yaml` | `/etc/loki/loki.yaml` |
| `alloy_config` | alloy | `config/alloy/config.alloy` | `/etc/alloy/config.alloy` |
| `grafana_datasource` | grafana | `config/grafana/provisioning/datasources/loki.yaml` | `/etc/grafana/provisioning/datasources/loki.yaml` |
| `grafana_dashboards` | grafana | `config/grafana/provisioning/dashboards/clingrove.yaml` | `/etc/grafana/provisioning/dashboards/clingrove.yaml` |
| `grafana_dashboard_logs` | grafana | `config/grafana/dashboards/logs-by-service.json` | `/etc/grafana/dashboards/logs-by-service.json` |
| `caddyfile` (`stack.proxy.yml`) | caddy | `config/caddy/Caddyfile` | `/etc/caddy/Caddyfile` |

Each name is `clingrove_<config>_${CONFIG_HASH_<CONFIG>}` (see [Config hashes](#config-hashes)).

## Secrets

All are `external: true`: create them on a manager before the first deploy. The stack never
creates them. Staging and production: `scripts/stack/create-secrets.sh`, see
[Secrets on a server](secrets.md) (formats, the age key pair, where to keep the encrypted copy,
how to read a password). The local Swarm (`make stack-up-local`) uses the dev values from
`secrets/`.

| Secret | Service | Holds |
|---|---|---|
| `postgres_password` | postgres | Superuser password (`POSTGRES_PASSWORD_FILE`). |
| `db_keycloak` | postgres, keycloak | Keycloak's database login. |
| `db_<svc>_owner`, `db_<svc>_app`, `db_<svc>_platform` | postgres | Role passwords, for every key in `db/services.txt`: tenant_admin, patient, scheduling, clinical, billing, document, notification, audit, reporting (27 secrets). |
| `db_tenant_admin_registry` | postgres | Extra role from `db/extra-roles.txt`. |
| `rabbitmq_definitions` | rabbitmq | Rendered definitions JSON (users with password hashes, vhost, permissions). Create from `make rabbit-definitions` output, `generated/rabbitmq-definitions.json`, rendered from that environment's secrets. |
| `kc_admin` | keycloak, keycloak-config | Bootstrap admin `kcadmin`. |
| `db_tenant_admin_owner`, `_app`, `_platform`, `_registry` | also tenant-admin | Its database logins (owner runs Flyway). |
| `db_patient_owner`, `_app`, `_platform` | also patient | Its database logins (owner runs Flyway). |
| `kc_tenant_admin_client_secret` | keycloak-config, tenant-admin | tenant-admin client secret. |
| `kc_patient_client_secret` | keycloak-config, patient | patient-service client secret (service token for clingrove-ocr). |
| `mq_tenant_admin`, `mq_patient` | tenant-admin, patient | RabbitMQ passwords; must match the users in `rabbitmq_definitions`. |
| `tenant_admin_field_key`, `tenant_admin_blind_key` | tenant-admin | Field encryption and blind-index keys. |
| `patient_field_key`, `patient_blind_key` | patient | Field encryption and blind-index keys. |
| `patient_intake_key`, `patient_intake_session_key`, `patient_captcha_key` | patient | Intake link, intake session and captcha keys. |
| `grafana_admin` | grafana | Password of the Grafana login `admin`. Read only when the Grafana volume is empty (first start). |

clingrove-ocr, the gateway and the web apps use no secret. Each service has the same secret list as in
compose.yml.

Not used here: `kc_dev_user_password` (no dev users; `:dev` in `secrets.manifest`). When `db/services.txt` or `db/extra-roles.txt` gains a line, add the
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
`db/extra-roles.txt`, `db/initdb/10-bootstrap.sh`, `config/rabbitmq/rabbitmq.conf`,
`generated/web/clinic.config.json`, `generated/web/platform.config.json`, `config/loki/loki.yaml`,
`config/alloy/config.alloy`, the three Grafana files under `config/grafana/` and
`config/caddy/Caddyfile`. A new
config needs a line in the script and a `CONFIG_HASH_*` variable in `stack.yml`.

The two web configs are generated, not committed: if one is missing, the script says to run
`scripts/stack/render-web-config.sh <env>` first. Their hashes change with the environment
(each has its own URLs) and with `APP_URL` (clinic only), `PLATFORM_URL` (platform only) or
`AUTH_URL` (both).

### Web runtime config

`scripts/stack/render-web-config.sh <env>` reads `AUTH_URL`, `APP_URL` and `PLATFORM_URL` from
`stack/env/<env>.env` (CR characters ignored; never from the shell) and fills
`stack/web/<app>.config.json.tmpl`:

| Key | clinic | platform |
|---|---|---|
| `authority` | `${AUTH_URL}/realms/clingrove` | `${AUTH_URL}/realms/clingrove` |
| `clientId` | `clingrove-web` | `clingrove-platform` |
| `redirectUrl`, `postLogoutRedirectUri` | `${APP_URL}` | `${PLATFORM_URL}` |

It stops with exit 1, writing nothing, on an unknown environment, a missing env file (copy
the `.example`), or a URL that is missing, empty, not `http(s)://host[:port]` or ends with a
slash. Both files are checked with jq before either is written, and are written with LF. For
`local` the output equals the dev `config.json` files of clingrove-web. These files are
served to browsers: never put a secret in them.

clingrove-web's nginx serves `/assets/config.json` with `Cache-Control: no-store`, so browsers
pick up a new config on the next load.

## Validation

- `make stack-check` (`scripts/stack/check.sh`, also in `make ci` and the CI job `stack-check`):
  renders the local web config, hashes, loads `local.env`, `images.env` and the hashes, runs
  `docker compose config -q` for `stack.yml` alone, with `stack.local.yml` and with `stack.proxy.yml` (and
  `docker stack config` when the CLI has it), and fails if `stack.yml` publishes a port, if any
  service but alloy mounts the Docker socket, if a `ghcr.io/clingrove` image has no `@sha256`
  digest, or if `internal` is not `internal: true` in any result. With `stack.proxy.yml` it also
  fails if anything but caddy publishes a port, with or without `stack.staging.yml`, if caddy publishes other ports than 80 and 443,
  if its image has no digest, or if the gateway and Keycloak do not trust exactly the subnet of
  `edge`. With `stack.staging.yml` it also fails if any image has no digest, if mailpit is not the only
  added service, if anything but mailpit is on `mail_view`, or if other services than Loki, Alloy and Grafana have 0 tasks; it prints the sum of the memory limits. It fails if production settings use Mailpit as `SMTP_HOST`.
- `docker compose -f stack/stack.yml config -q` with the three sources loaded.
- `scripts/stack/render-web-config.sh <env>` first: `config -q` fails on a missing
  `CONFIG_HASH_WEB_*` otherwise.
- `docker stack config -c stack/stack.yml` (Docker 25+ only) checks it with Swarm's own loader.
- `make lint` runs yamllint on `stack/`.

## Measured memory (local Swarm)

Measured with `docker stats --no-stream` on 2026-12-21, right after `make stack-up-local` and
`make stack-smoke-local` (idle, no users; Docker Desktop, 12 CPUs, 15.5 GiB). Starting values,
not a load test.

| Service | Used | Limit |
|---|---|---|
| postgres | 95 MiB | 1g |
| rabbitmq | 139 MiB | 512m |
| keycloak | 616 MiB | 1g |
| tenant-admin | 363 MiB | 1g |
| patient | 366 MiB | 1g |
| clingrove-ocr | 541 MiB | 2g |
| gateway | 222 MiB | 512m |
| web-clinic | 11 MiB | 128m |
| web-platform | 11 MiB | 128m |
| web-intake | 10 MiB | 128m |
| loki | 63 MiB | 512m |
| alloy | 62 MiB | 256m |
| grafana | 290 MiB | 512m |
| mailpit (`stack.local.yml` only) | 9 MiB | 128m |
| **Total** | **about 2.8 GiB** | **about 9.3 GiB** |

keycloak-config is a one-shot task (512m limit) and is not running at that point.

## Open decisions

- **One postgres inside Swarm vs primary and replica outside it.** This stack runs a single
  postgres as a Swarm service with a named volume, the same as the dev stack. HLD-001 §11 shows
  a primary and a replica outside Swarm. To decide: keep postgres in the stack (simple, one
  node holds the volume, needs a placement constraint once there are several nodes) or move
  it out (managed or VM-based primary and replica; the stack then drops the postgres service,
  and the bootstrap runs against the external server). Until then, a multi-node Swarm needs a
  placement constraint for postgres and rabbitmq so their volumes stay on one node.
- **Migrations and replicas.** Flyway runs at service startup and each service has one
  replica. HLD-001 §11 asks for a one-off migration task and two or more replicas per service.
- **Loki storage (D-06).** Loki stores logs on its volume, on one node's disk. HLD-001 §8.4
  asks for object storage. Until D-06 is decided, a multi-node Swarm needs a placement
  constraint for loki so its volume stays on one node.
- **Log retention (D-08).** Logs are kept 7 days (`retention_period: 168h` in
  `config/loki/loki.yaml`, as the dev stack) until D-08 is decided.
- **Docker socket proxy.** Alloy mounts the Docker socket read-only, which is still
  root-equivalent on the node. HLD-001 suggests a Docker socket proxy in production, which
  exposes only the calls Alloy needs.
- **Grafana address.** Only the local Swarm publishes Grafana (port 3000, `stack.local.yml`).
  `stack.yml` gives it no address: staging and production still need one (proxy route).
