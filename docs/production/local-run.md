# Local Swarm run

Runs the whole production stack (`stack/stack.yml`) on a single-node Docker Swarm on this
laptop, with the released images pinned in `deploy/images.env`, to check that the stack starts
and works before staging. The dev stack (`compose.yml`) is not used and stays as it is.

There are two modes, one at a time, with the same data:

- **HTTP** (`make stack-up-local`): the gateway and Keycloak answer directly. Most of this page.
- **HTTPS** (`make stack-up-local-https`): behind [Caddy](proxy.md), as in production, with its own
  test certificates. See [HTTPS run](#https-run).

> **Warning.** Swarm cannot bind a published port to 127.0.0.1, so ports 8080, 8180, 3000
> and 8025 (HTTPS: 80, 443, 3000 and 8025) are open on **every network interface** of the laptop while the stack runs.
> Use made-up data only, never real patient data, and stop the stack when you are done.

**Contents**

- [Requirements](#requirements)
- [Commands](#commands)
- [Addresses](#addresses)
- [Browser checklist](#browser-checklist)
- [HTTPS run](#https-run)
- [What the scripts do](#what-the-scripts-do)
- [Troubleshooting](#troubleshooting)
- [Back to the dev stack](#back-to-the-dev-stack)
- [Leaving the Swarm](#leaving-the-swarm)
- [What this run does not cover](#what-this-run-does-not-cover)

## Requirements

- Docker Desktop (or a local Docker Engine) with **10 GB of memory or more** for Docker. The
  memory limits of the stack add up to about 9.3 GiB (idle it uses about 2.8 GiB, see
  [Measured memory](stack.md#measured-memory-local-swarm)); the script warns below 10 GB.
  Tested with Docker Desktop on Docker Engine 20.10.22 and Compose 2.15.1; `mode: host` ports work there.
- Git Bash on Windows (not PowerShell, see [Which terminal on Windows](../running/ide.md)),
  `make`, `jq`, `curl`, `openssl`.
- `secrets/` filled (`make init`).
- `../clingrove-keycloak` next to this repo (or `CLINGROVE_KEYCLOAK_DIR`): its
  `scripts/apply-admin-permissions.sh` runs after the realm import.
- A GHCR login that can read the `ghcr.io/clingrove` images:
  `docker login ghcr.io -u <your GitHub user> --password-stdin` with a GitHub token
  (`read:packages`) on stdin. The script never asks for or prints a token.
- The dev stack stopped (`make down`) and ports 8080, 8180, 3000 and 8025 free.
- The Docker daemon on this machine: no remote `DOCKER_HOST` or Docker context.

## Commands

| Command | What it does |
|---|---|
| `make stack-check` | Checks `stack/stack.yml` alone, with `stack/stack.local.yml`, with `stack/stack.proxy.yml` and with the files of the HTTPS run (no secrets, daemon or running stack needed). Also runs in `make ci` and in CI. |
| `make stack-up-local` | Checks, pulls the images, starts a single-node Swarm if needed, creates the Docker secrets, deploys stack `clingrove`, waits until everything runs (up to 15 minutes), then applies tenant-admin's Keycloak admin permissions. Safe to run again: it updates the stack in place. |
| `make stack-smoke-local` | Smoke tests, PASS or FAIL per check (see [What the scripts do](#what-the-scripts-do)). |
| `make stack-up-local-https`, `make stack-smoke-local-https` | The same two for the [HTTPS run](#https-run). |
| `make stack-super-user-local` | In either mode: creates the Super User `super.local@example.test` (the released realm has no users). Running it again changes nothing. |
| `make stack-down-local` | In either mode: removes the stack and the Docker secrets with label `clingrove.env=local`. Volumes and the Swarm are kept, so the next `stack-up-local` or `stack-up-local-https` finds the same data (the Super User too). |
| `make stack-reset-local` | **Destructive.** Like `stack-down-local`, then deletes the `clingrove_stack_*` volumes after you type `yes` (`RESET_CONFIRM=yes` skips the question). The dev volumes are never touched. |

A first run:

```bash
make down                     # the dev stack, if it runs
make stack-up-local
make stack-smoke-local
make stack-super-user-local
```

## Addresses

| What | Address | Login |
|---|---|---|
| Clinic app | http://app.localhost:8080 | Org Admin and clinic users (created from the platform app) |
| Platform app | http://platform.localhost:8080 | `super.local@example.test`, password in `secrets/kc_dev_user_password`, plus an authenticator app |
| Patient intake | http://intake.localhost:8080 | none (opened from an intake link) |
| Keycloak | http://127.0.0.1:8180 | admin console: `kcadmin`, password in `secrets/kc_admin` |
| Grafana | http://127.0.0.1:3000 | `admin`, password in `secrets/grafana_admin` |
| Mailpit | http://127.0.0.1:8025 | none: every email Keycloak sends |

`*.localhost` resolves to 127.0.0.1 in browsers. The host names and URLs come from
`stack/env/local.env` (the same as the dev stack).

## Browser checklist

The logins need an authenticator app (MFA for SUPER_USER, ORG_ADMIN and clinic roles), so
these steps are done by hand after `make stack-super-user-local`:

1. **Super User login.** Open http://platform.localhost:8080, log in with
   `super.local@example.test` and the password from `secrets/kc_dev_user_password`. Keycloak
   asks you to set up an authenticator app: scan the code, enter a code. The platform app
   opens.
2. **Create an organization** in the platform app, with a made-up name.
3. **Org Admin invite.** Invite an Org Admin for it with a made-up address
   (`something@example.test`). Open Mailpit (http://127.0.0.1:8025): the invite email is
   there. Follow its link, set a password and an authenticator app.
4. **Clinic login.** Open http://app.localhost:8080 and log in as that Org Admin. The clinic
   app opens on the new organization.
5. **Intake page.** Open http://intake.localhost:8080 (or an intake link made in the clinic
   app): the intake page loads.
6. **Grafana.** Open http://127.0.0.1:3000, log in as `admin`, open the dashboard
   *Logs by service*: logs with `env=local` of gateway, tenant-admin, patient and keycloak.

## HTTPS run

The same stack behind Caddy, with `stack/stack.yml`, `stack/stack.proxy.yml` and
`stack/stack.local-https.yml` (Mailpit and Grafana's port), and the settings in
`stack/env/local-https.env`. Ports 80 and 443 must be free; 8080 and 8180 are not published.

```bash
make stack-down-local         # if the HTTP mode runs
make stack-up-local-https
make stack-smoke-local-https
make stack-super-user-local   # once; the user is kept in the database
```

| What | Address |
|---|---|
| Clinic app | https://app.tls.localhost |
| Platform app | https://platform.tls.localhost |
| Patient intake | https://intake.tls.localhost |
| Keycloak | https://auth.tls.localhost (admin console: https://auth.tls.localhost/admin/) |
| Grafana, Mailpit | http://127.0.0.1:3000, http://127.0.0.1:8025 (not behind Caddy) |

The logins are the same as [above](#addresses). The names differ from the dev stack's on purpose: a
browser that remembers HTTPS for `app.localhost` could no longer open the dev stack.

### Certificate warning

The certificates come from a test authority that Caddy made itself, so the browser warns about
each address. That is expected here, and only here.

- Open **https://auth.tls.localhost first** and accept the warning, then the app. The apps call that
  address in the background, where the browser cannot ask: without this the login fails.
- Do not add the test authority to the trusted certificates of Windows or the browser.
- Scripts trust it explicitly: `up` and `smoke` copy its public certificate to
  `generated/caddy-local-root.crt` (gitignored) and pass it to curl. Nothing turns checks off.
- It is kept in the volume `clingrove_stack_caddy`, so `make stack-down-local` and a new `up` keep it.
  `make stack-reset-local` deletes it. The certificates of the four addresses last 12 hours and Caddy
  renews them; the authority stays the same.

### HSTS

The gateway sends no HSTS header here (`HSTS_ENABLED=false`). Keycloak always sends one, for
`auth.tls.localhost` and names below it. It cannot reach the dev addresses: `app.localhost`,
`platform.localhost` and `intake.localhost` are not below that name, and browsers ignore HSTS for
IP addresses such as `127.0.0.1`. Browsers also ignore it on a page with a certificate warning.

### Going back

```bash
make stack-down-local         # stops either mode; volumes stay
make stack-up-local           # HTTP mode, or: make up for the dev stack
```

Each start runs `keycloak-config` again. It sets the login return addresses of that mode, and `up` fails if
Keycloak does not accept them. Changing the mode without `make stack-down-local` is refused.

### What the HTTPS smoke tests add

`make stack-smoke-local-https` runs checks 1 to 7 [below](#what-the-scripts-do) over HTTPS, then:

- 8 and 9: certificates (with fingerprints), redirects from `http://`, unknown hosts refused.
- 10 and 11: https addresses in `config.json`, the issuer, and the login return addresses.
- 12: a real login with password and authenticator code, and an API call with its token. It uses a
  temporary Super User `smoke.https` and deletes it.
- 13: `/admin` and `/realms/master` answer 404 outside `KEYCLOAK_ADMIN_CIDRS`, tested from a container
  on `edge`.
- 14 and 15: HSTS as described above; 8080, 8180 and 8081 cannot be reached.
- 16: a burst with made-up `X-Forwarded-For` addresses still gets 429.

### What the HTTPS run cannot prove

- **Let's Encrypt**: getting a real certificate, and the DNS and firewall it needs.
- **Renewal** of a Let's Encrypt certificate.
- **Real visitor addresses**: Docker Desktop gives Caddy one Docker address for every caller outside
  Docker. So the allow-lists here contain Docker's range, which lets your whole network open the admin
  console, and limits per visitor cannot be told apart. Check both on staging.

## What the scripts do

`make stack-check` (`scripts/stack/check.sh`) renders the local web config, computes the
config hashes, loads `stack/env/local.env`, `deploy/images.env` and the hashes, then runs
`docker compose config -q` on `stack.yml` alone, with `stack.local.yml`, with
`stack.proxy.yml` and with the files of the HTTPS run (and
`docker stack config` when the Docker CLI has it, Docker 25+). It fails if `stack.yml`
publishes a port, if any service but alloy mounts the Docker socket, if a
`ghcr.io/clingrove` image has no `@sha256` digest, or if the network `internal` is not
`internal: true` in any result, or if a `${VAR:?message}` message has a hyphen (older
`docker stack deploy` reads it as a default value).

`make stack-up-local` (`scripts/stack/up-local.sh`):

1. Checks, and changes nothing if one fails: local daemon, no running containers of compose
   project `clingrove` (otherwise: `make down`), ports free or used by this stack,
   `make check-secrets`, Swarm inactive or a single node, no Docker secret of the stack
   without the label `clingrove.env=local`. Warns below 10 GB of Docker memory.
2. Pulls every image of the merged config.
3. `docker swarm init --advertise-addr 127.0.0.1 --listen-addr 127.0.0.1:2377` if Swarm is
   inactive.
4. Creates only the missing Docker secrets (names from the merged config), with the label
   `clingrove.env=local`, from `secrets/<name>`; `rabbitmq_definitions` from
   `generated/rabbitmq-definitions.json` after `make rabbit-definitions`. Values are passed
   as files, never on the command line.
5. `docker stack deploy --with-registry-auth -c stack/stack.yml -c stack/stack.local.yml clingrove`.
6. Waits up to 15 minutes (`STACK_WAIT_SECONDS`) until every service has all its tasks
   running and healthy, no rolling update is still going on, and `keycloak-config` has
   completed. An update that Swarm rolled back or paused fails at once. On a timeout or a failed
   keycloak-config it prints `docker service ps` and the last logs of the services that are
   not ready, and exits 1.
7. Runs `apply-admin-permissions.sh` from clingrove-keycloak against
   http://127.0.0.1:8180 with `secrets/kc_admin`, as `make kc-apply` does, and checks that Keycloak
   accepts the login return addresses of the clinic and platform apps.

`stack/stack.local.yml` adds, for the local Swarm only: ports in long form with
`mode: host` (gateway 8080, Keycloak 8180 to 8080, Grafana 3000, Mailpit 8025), Grafana on
`edge` too (a port cannot be published from an `internal: true` network), `attachable: true`
on both networks (the smoke tests run throwaway containers on `clingrove_internal`), and
Mailpit (`axllent/mailpit:v1.34.0`, 128m). `stack/env/local.env` points the realm SMTP at
it (`mailpit:1025`, no STARTTLS).

`make stack-smoke-local` (`scripts/stack/smoke-local.sh`):

1. `scripts/smoke-s2s.sh --stack`: patient's service token, its `iss`, clingrove-ocr accepts it.
2. The app, platform and intake hosts return HTML.
3. `assets/config.json` of clinic and platform equals `generated/web/<app>.config.json`.
4. The Content-Security-Policy contains `AUTH_URL`; no `Strict-Transport-Security` header.
5. `GET /api/v1/patients` on the app host without a token is 401.
6. `/api/v1/platform/x` on the app host and `/api/v1/admin/x` on the intake host are 404.
7. Through Grafana: Loki has lines with `env=local` for gateway, patient and tenant-admin
   (last hour), and no service `alloy`.

Gateway requests are spaced 0.25 s apart, below the gateway's anonymous limit of 10 per second.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `the dev stack (compose project clingrove) is running` | `make down`, then again. |
| `the stack is running in the other mode` | `make stack-down-local`, then again. |
| HTTPS: the app opens but the login fails or stays blank | Open https://auth.tls.localhost and accept the certificate warning there too. |
| `port 8080 is in use by another program` | Find it: `netstat -ano \| findstr :8080`. 8180 can be held by the `clingrove-keycloak-ci` compose project of the keycloak repo. |
| `pull failed` with `denied` or `unauthorized` | `docker login ghcr.io -u <user> --password-stdin` (token with `read:packages`). |
| `Docker secret ... exists without the label clingrove.env=local` | A secret of the same name was made by hand or by something else. Remove it (`docker secret rm <name>`) or use another Swarm. |
| A changed file in `secrets/` has no effect | Docker secrets cannot change. `make stack-down-local` removes them; the next `stack-up-local` creates them again. A changed database password also needs `make stack-reset-local` (the volume keeps the old one). |
| Timeout: a service never gets ready | The script prints `docker service ps` and its logs. More: `docker service ps --no-trunc clingrove_<service>`, `docker service logs clingrove_<service>`. |
| keycloak-config failed | Its logs are printed. Fix the cause, then `docker service update --force clingrove_keycloak-config` or `make stack-up-local` again. |
| A page does not load, ports look fine | `docker ps --filter label=com.docker.stack.namespace=clingrove`: each published port shows as `0.0.0.0:<port>->`. |
| Grafana login fails | Grafana reads `secrets/grafana_admin` only on its first start (empty `clingrove_stack_grafana`). `make stack-reset-local` starts over. |

## Back to the dev stack

```bash
make stack-down-local         # removes the stack; its volumes stay
make up                       # or up-apps, up-obs, ...
```

The two stacks never share a volume: the Swarm stack uses `clingrove_stack_pgdata`,
`clingrove_stack_rabbitmq`, `clingrove_stack_loki`, `clingrove_stack_alloy` and
`clingrove_stack_grafana`; the dev stack its own. Both use the network name
`clingrove_internal`, so they cannot run at the same time. Compose runs fine while this
machine is in a Swarm.

## Leaving the Swarm

`make stack-down-local` keeps the Swarm. To leave it (after `stack-down-local`):

```bash
docker swarm leave --force
```

This also deletes every Docker secret and config left in the Swarm. Volumes are kept.

## What this run does not cover

- **TLS**: the HTTP mode is plain HTTP. The [HTTPS run](#https-run) covers it, with
  [limits](#what-the-https-run-cannot-prove).
- **Real hosts**: `*.localhost` and 127.0.0.1 only.
- **Staging secrets**: the Docker secrets are the dev values from `secrets/`.
- **Proxy behavior**: only the HTTPS run has the [reverse proxy](proxy.md). Allow-lists and rate
  limits with real visitor addresses are not tested in either mode.
- **Several nodes**: one node only; placement constraints, volume locality and overlay
  traffic between nodes are not tested.
