# Running the Clingrove stack locally: services in your IDE

How to run the services you're working on in your IDE, e.g. tenant-admin in IntelliJ,
and the web app in VS Code, so you can debug and change their code, while everything
else keeps running in Docker. Part of [Running the Clingrove stack locally](README.md)
in the [clingrove-infra docs](../overview.md).

**Contents**

- [Why](#why)
- [Quick start: step by step](#quick-start-step-by-step)
- [Today: everything in Docker](#today-everything-in-docker)
- [IDE mode: you choose what moves out](#ide-mode-you-choose-what-moves-out)
- [The one problem: finding each other](#the-one-problem-finding-each-other)
- [The service table](#the-service-table)
- [Fix 1: the gateway's address book](#fix-1-the-gateways-address-book)
- [Fix 2: each IDE service's addresses](#fix-2-each-ide-services-addresses)
- [What make up-ide does](#what-make-up-ide-does)
- [One request, start to end](#one-request-start-to-end)
- [What changes, what doesn't](#what-changes-what-doesnt)
- [Your day in IDE mode](#your-day-in-ide-mode)
- [Adding a new service, e.g. patient](#adding-a-new-service-eg-patient)
- [Why the gateway stays in Docker](#why-the-gateway-stays-in-docker)
- [Later: services calling each other](#later-services-calling-each-other)
- [Decisions and open points](#decisions-and-open-points)

## Why

You can't put a breakpoint in code that runs inside a Docker container, and every code
change means rebuilding the image (`make up-apps`). In IDE mode the services you work on
run in your IDE instead: breakpoints work, and a change reloads in seconds.

Today you work on tenant-admin; later on patient, or both. So you **choose, each time
you start**, which services run in your IDE.

## Quick start: step by step

The short path, from nothing running to a breakpoint. Each step links to its details
further down. Run the `make` commands in the `clingrove-infra` folder, **in Git Bash on
Windows**, see [Which terminal on Windows](#which-terminal-on-windows).

1. **Check the tools and ports:** `make doctor`. It must end with
   `doctor: all checks passed`; for each `FAIL`, see
   [Checking the ports](#checking-the-ports).
2. **Start Docker's part:** `make up-ide IDE="tenant-admin"`. Everything else starts in
   Docker; tenant-admin and the web apps are left for your IDEs.
3. **IntelliJ, first time only:** create the run configuration `tenant-admin (IDE mode)`,
   with the output of `make ide-env s=tenant-admin` pasted as its environment variables.
   See [IntelliJ: the run configuration](#intellij-the-run-configuration).
4. **IntelliJ:** **Debug** `tenant-admin (IDE mode)`. It listens on port 8090.
5. **VS Code:** in `clingrove-web`, `npm ci` the first time, then
   `npm run start:clinic` (port 4200). For the platform app, `npm run start:platform`
   (port 4201) in a second terminal. See [VS Code: the web app](#vs-code-the-web-app).
6. **Check the wiring:** `make test-ide`.
7. **Browser:** `http://app.localhost:8080` (platform: `http://platform.localhost:8080`),
   never `localhost:4200`. Log in as a [dev user](../identity/dev-users.md).
8. **Edit code:** Ctrl+F9 in IntelliJ reloads code inside existing methods; anything
   bigger needs a restart. See
   [Run or Debug, and what reloads](#run-or-debug-and-what-reloads).
9. **Done:** stop the apps in your IDEs, then `make down`. Or put everything back in
   Docker with `make up-apps`, see [Back to make up-apps](#back-to-make-up-apps).

### Which terminal on Windows

Use **Git Bash** for every `make` command. Each target runs `bash scripts/…`, and the
`bash` it finds depends on the terminal:

| Terminal | `bash` it finds | Result |
|---|---|---|
| Git Bash | Git's own bash | Works |
| PowerShell or cmd | `C:\Windows\System32\bash.exe`, the **WSL** launcher, first on Windows' PATH | Fails, e.g. `wsl: Failed to mount C:\` and `wsl: Failed to translate 'C:\clingrove\clingrove-infra'` |

In Git Bash:

```bash
cd /c/clingrove/clingrove-infra
make doctor
```

If Git Bash says `make: command not found`, `make` is installed but its folder isn't on
Git Bash's PATH. Find it with `where make` in PowerShell, and add it, e.g. for
`winget install ezwinports.make`:

```bash
export PATH="/c/Users/$USERNAME/AppData/Local/Microsoft/WinGet/Packages/ezwinports.make_Microsoft.Winget.Source_8wekyb3d8bbwe/bin:$PATH"
```

Put that line in `~/.bashrc` to keep it.

**If you must stay in PowerShell**, put Git's bash before WSL's, for this window only:

```powershell
$env:Path = "C:\Program Files\Git\usr\bin;" + $env:Path
make doctor
```

### Checking the ports

`make doctor` changes nothing. It checks two things and prints a `fix:` line under
each `FAIL`:

- **Tools:** docker (and that Docker Desktop is running), docker compose v2, make,
  openssl, jq, curl.
- **Ports on `127.0.0.1`:** 5432 (postgres), 5672 and 15672 (rabbitmq), 8180
  (keycloak), 3000 (grafana). Each must be **free**, or **used by this stack**: a
  container of the `clingrove` compose project already holds it.

A good run:

```
ports (127.0.0.1):
  ok    5432 used by this stack (postgres)
  ok    5672 free
  ok    15672 free
  ok    8180 used by this stack (keycloak)
  ok    3000 free
doctor: all checks passed
```

`free` and `used by this stack` are both fine: `make up-ide` starts or reuses them. A
`FAIL` looks like this:

```
  FAIL  5432 is used by another process
        fix: stop it (find it with: lsof -i :5432  or on Windows: netstat -ano | findstr :5432)
```

**Find who holds the port.** In PowerShell or cmd:

```powershell
netstat -ano | findstr :5432          # last column: the process id (PID)
tasklist /fi "PID eq 1234"            # the program behind that PID
docker ps --filter "publish=5432"     # or a container outside this stack
```

**Stop it**, by what you found:

| Holder | Usual port | Stop it with |
|---|---|---|
| A PostgreSQL installed on your computer (`postgres.exe`) | 5432 | Services (`services.msc`) → `postgresql-x64-…` → **Stop**. Set **Startup type: Manual** so it doesn't come back after a restart |
| The `clingrove-keycloak-ci` container | 8180 | `docker stop clingrove-keycloak-ci` |
| Another container, e.g. from another project | any | `docker stop <name>` |
| A `com.docker.backend.exe` that holds the port, but no container shows it | any | Restart Docker Desktop |
| Another program | any | Close it, or `taskkill /PID 1234` |

Then run `make doctor` again, until `doctor: all checks passed`.

**Never move a port instead**, e.g. postgres to 5433. `make ide-env` always prints
`127.0.0.1:5432` for the database, so your IDE service would silently talk to the other
postgres.

### More than one service in your IDE

`IDE=` takes a list. tenant-admin and patient are both onboarded, so you can start both:

```
make up-ide IDE="tenant-admin patient"
```

Then, for **each** service in the list:

- **One run configuration**, made once, with that service's own environment:
  `make ide-env s=patient`. Don't reuse tenant-admin's: the port, database and secrets
  differ.
- **Start it in IntelliJ.** Each one has its own port from the
  [service table](#the-service-table), e.g. tenant-admin 8090, patient 8092. IntelliJ
  runs them side by side; use the **Services** tool window to see them all.

The services not in `IDE=` keep running in Docker. To change the list, stop the IDE
services that leave it, and run `make up-ide` again with the new list.

**Onboarded means** the service has its line in `config/ide-services.txt`. Today
tenant-admin and patient have one; any other name, e.g. `make up-ide IDE="billing"`, stops
with "unknown service" and the list of valid names, before anything changes. To onboard a new service, follow
[Adding a new service, e.g. patient](#adding-a-new-service-eg-patient).

A service in `IDE=` that you haven't started in IntelliJ answers **503** through the
gateway. Start it, and the next request works.

## Today: everything in Docker

```mermaid
flowchart LR
  B(["Browser"])
  subgraph D["Docker"]
    GW["gateway"]
    TA["tenant-admin"]
    PA["patient"]
    WEB["web app"]
    CORE[("postgres · rabbitmq<br/>keycloak · mailpit")]
  end
  B --> GW
  GW --> TA
  GW --> PA
  GW --> WEB
  TA --> CORE
  PA --> CORE

  classDef docker fill:#dbeafe,stroke:#2563eb
  class GW,TA,PA,WEB,CORE docker
```

Everything is a container. The containers find each other by name, e.g. `tenant-admin`
or `postgres` (see [Networking: Docker basics](../networking/basics.md)).

## IDE mode: you choose what moves out

You name the services you want in your IDE with `IDE=`. Everything else stays in Docker:

```text
make up-ide IDE="tenant-admin"            # tenant-admin in the IDE
make up-ide IDE="patient"                 # only patient in the IDE
make up-ide IDE="tenant-admin patient"    # both in the IDE
make up-ide                               # no service in the IDE, only the web app
```

**The rule:**

| Part | Where it runs in IDE mode |
|---|---|
| postgres, rabbitmq, keycloak, mailpit | Always Docker |
| gateway | Always Docker |
| Web app (clinic and platform) | **Always your IDE** (VS Code) |
| A business service **in** `IDE=` | **Your IDE** (IntelliJ) |
| A business service **not in** `IDE=` | Docker |

Each business service is in exactly one place: never both, never neither.

For example, with `make up-ide IDE="tenant-admin"` and patient's container started
(patient isn't in `APPS_SERVICES` yet, see
[A service in the table but not started anywhere](ide-new-service.md#a-service-in-the-table-but-not-started-anywhere)):

```mermaid
flowchart LR
  B(["Browser"]) --> GW
  subgraph D["Docker"]
    GW["gateway"]
    PA["patient"]
    CORE[("postgres · rabbitmq<br/>keycloak · mailpit")]
  end
  subgraph Y["Your IDEs"]
    TA["tenant-admin<br/>IntelliJ :8090"]
    WEB["web app<br/>VS Code :4200"]
  end
  GW --> TA
  GW --> PA
  GW --> WEB
  TA --> CORE
  PA --> CORE

  classDef docker fill:#dbeafe,stroke:#2563eb
  classDef ide fill:#dcfce7,stroke:#16a34a
  class GW,PA,CORE docker
  class TA,WEB ide
```

- **Blue, in Docker:** the core, the gateway, and patient, because it isn't in `IDE=`.
- **Green, in your IDEs:** tenant-admin, because it's in `IDE=`, and the web app, always.

The arrows are the same as today. Only where the green boxes live has changed.

## The one problem: finding each other

When a service moves out of Docker, **its address changes**, and Docker's container
names stop working for it. That breaks two conversations:

**Conversation 1: the gateway needs to talk to the services and the web app.**

- When the browser asks for the app's page, the gateway passes it on to the **web app**.
- When the browser calls the API, e.g. `/api/v1/admin/…`, the gateway passes it on to
  the **service** behind that path, e.g. tenant-admin.

Today the gateway finds them by container name, e.g. `tenant-admin`. For a service in
your IDE that container doesn't exist, so **the gateway can't find it**.

**Conversation 2: a service in your IDE needs to talk to postgres, RabbitMQ and
Keycloak.**

- **postgres:** to read and save its data.
- **RabbitMQ:** to send and receive events.
- **Keycloak:** to check tokens, and for tenant-admin, to create users and send invites.

In Docker a service finds them by container name, `postgres`, `rabbitmq`, `keycloak`.
In your IDE it runs outside Docker, and container names only work inside Docker, so
**it can't find them**.

| Conversation | Who talks | To whom | Breaks because |
|---|---|---|---|
| 1 | gateway | each IDE service, and the web app | They're no longer containers |
| 2 | each IDE service | postgres, RabbitMQ, Keycloak | The service is no longer in Docker |

Services left in Docker are not affected: they keep using container names. Fix 1
repairs conversation 1, Fix 2 repairs conversation 2.

## The service table

Both fixes need to know, for each service, **which port it uses in your IDE**. One
small file lists every service that can run in the IDE, `config/ide-services.txt`:

```text
# service       port   management   gateway setting
tenant-admin    8090   8091         TENANT_ADMIN_URI
patient         8092   8093         PATIENT_URI
```

Today it has two lines: tenant-admin and patient.

| Column | Meaning |
|---|---|
| service | The name you put in `IDE=`, and its name in `compose.yml` |
| port | Where it listens in your IDE. Each service has its own, so several can run together. |
| management | Its health and actuator port in your IDE |
| gateway setting | The gateway setting that holds this service's address |

**Why not port 8080?** On your computer, 8080 is the gateway's door. Two programs can't
share a port, so IDE services start at 8090 and go up by 2: 8090 and 8091 for the first,
8092 and 8093 for the next, and so on.

The web app's ports are fixed: **4200** for the clinic app, **4201** for the platform
app, the ports `npm run start:clinic` and `npm run start:platform` already use.

## Fix 1: the gateway's address book

The gateway is like a **receptionist with an address book**: for each kind of request,
it looks up where to send it. In IDE mode, `make up-ide` changes the entries of the
services in `IDE=`, and of the web app. The rest stay as they are.

With `IDE="tenant-admin"`:

| Request | Goes to | Why |
|---|---|---|
| `…/api/v1/admin/**`, `…/api/v1/platform/**` | `http://host.docker.internal:8090` | tenant-admin is in `IDE=` |
| `…/api/v1/patient/**` | `http://patient:8080`, its container | patient isn't in `IDE=` |
| `app.localhost:8080/` | `http://host.docker.internal:4200` | The web app is always in the IDE |
| `platform.localhost:8080/` | `http://host.docker.internal:4201` | Same |

**`host.docker.internal`** is a special name: from inside a container it means *"the
computer Docker runs on"*, i.e. your computer, where your IDEs run.

```text
   Docker                                   Your computer
 ┌──────────────┐   host.docker.internal   ┌───────────────────────────┐
 │   gateway    │ ───────── :8090 ───────▶ │ tenant-admin  (IntelliJ)  │
 │              │ ───────── :4200 ───────▶ │ web app       (VS Code)   │
 │              │                          └───────────────────────────┘
 │              │ ── patient:8080 ──▶ patient container (Docker)
 └──────────────┘
```

**How the address book is set.** The gateway already reads each address from a setting
(`TENANT_ADMIN_URI`, `WEB_CLINIC_URI`, `WEB_PLATFORM_URI`). In `compose.yml` each one
gets a default:

```yaml
  gateway:
    environment:
      TENANT_ADMIN_URI: ${TENANT_ADMIN_URI:-http://tenant-admin:8080}
      WEB_CLINIC_URI: ${WEB_CLINIC_URI:-http://web-clinic:8080}
      WEB_PLATFORM_URI: ${WEB_PLATFORM_URI:-http://web-platform:8080}
      SPRING_CLOUD_GATEWAY_SERVER_WEBFLUX_HTTPCLIENT_RESPONSETIMEOUT: ${GATEWAY_RESPONSE_TIMEOUT:-10s}
    extra_hosts:
      - "host.docker.internal:host-gateway"
```

Read it as: *"use the value `make` gives; if it gives none, use the container"*.

- `make up-apps` gives none, so everything stays as in the full stack.
- `make up-ide IDE="tenant-admin"` gives
  `TENANT_ADMIN_URI=http://host.docker.internal:8090`, taken from the service table,
  and `WEB_CLINIC_URI` / `WEB_PLATFORM_URI` pointing at ports 4200 and 4201.

`extra_hosts` makes `host.docker.internal` work on Linux too; Docker Desktop already
knows the name.

**The waiting time.** The gateway waits 10 seconds for a service, then answers 504. A
request held at a breakpoint would fail after 10 seconds, so `make up-ide` also gives
`GATEWAY_RESPONSE_TIMEOUT=10m`. `make up-apps` gives none: back to 10 seconds.

**The rate limit before login.** Before login the gateway allows 20 requests at once,
then 10 per second, per IP. The production web build is a few files, but a dev-server
page load fetches hundreds of unbundled files (`/@fs/…/vite/deps/chunk-*.js`) and got
429 Too Many Requests. So `make up-ide` also gives `GATEWAY_RATE_LIMIT_ANON_CAPACITY=2000`
and `GATEWAY_RATE_LIMIT_ANON_REFILL=1000`. `make up-apps` gives none: back to 20 and 10.

Only these two change. CSP, the per-user rate limit after login, token and role checks
stay as in production.

## Fix 2: each IDE service's addresses

A service in your IDE reaches the core through the **doors Docker already opens on your
computer**, the published ports:

```text
   Your computer                                     Docker
 ┌────────────────────────┐                    ┌───────────────┐
 │                        │ ── 127.0.0.1:5432 ▶│ postgres      │
 │ service in IntelliJ    │ ── 127.0.0.1:5672 ▶│ rabbitmq      │
 │                        │ ── 127.0.0.1:8180 ▶│ keycloak      │
 └────────────────────────┘                    └───────────────┘
```

The settings follow **one pattern for every service**:

| Setting | In Docker | In your IDE |
|---|---|---|
| Its own port | 8080 | From the service table, e.g. **8090** |
| Management port | 8081 | From the service table, e.g. **8091** |
| Database | `postgres:5432/clingrove_<service>` | `127.0.0.1:5432/clingrove_<service>` |
| RabbitMQ | `rabbitmq:5672` | `127.0.0.1:5672` |
| Keycloak | `keycloak:8080` | `127.0.0.1:8180` |
| Passwords and keys | Files in `/run/secrets/` | The same files, in this repo's `secrets/` folder, named by `CLINGROVE_SECRETS_DIR` |

Secrets need **one setting**, `CLINGROVE_SECRETS_DIR`: the folder the service reads its
secret files from. In Docker it isn't set and the service uses `/run/secrets`; in your IDE
it is this repo's `secrets/` folder, as it is: no copies, no subfolders. tenant-admin reads
all eight of its secrets from it (CLG-150).

A service that needs **extra, non-secret settings** in the IDE can get a small file with
only those, `config/ide/<service>.env`, one `KEY=value` per line. None needs one today.

**You don't type these.** `make ide-env` prints them for one service, ready to paste
into IntelliJ's run configuration under **Environment variables**:

```text
$ make ide-env s=tenant-admin
SERVER_PORT=8090
MANAGEMENT_SERVER_PORT=8091
DB_URL=jdbc:postgresql://127.0.0.1:5432/clingrove_tenant_admin
RABBITMQ_HOST=127.0.0.1
RABBITMQ_PORT=5672
KC_ISSUER_URI=http://127.0.0.1:8180/realms/clingrove
KC_JWK_SET_URI=http://127.0.0.1:8180/realms/clingrove/protocol/openid-connect/certs
KC_BASE_URL=http://127.0.0.1:8180
TZ=UTC
CLINGROVE_SECRETS_DIR=C:/clingrove/clingrove-infra/secrets
```

It prints addresses and the **path** to the secrets folder, **never the passwords**: the
service reads the files itself, as it does from `/run/secrets/` in Docker. The path is
absolute, with forward slashes, so it works on Windows too. Then come the lines of
`config/ide/<service>.env`, if that file exists. An unknown `s=` stops with the valid
names. You paste once per service; the run configuration keeps them.

The web app needs no settings: it only talks to the gateway, at its own address.

## What make up-ide does

```mermaid
sequenceDiagram
  autonumber
  actor You
  participant M as make up-ide
  participant T as config/ide-services.txt
  participant D as Docker

  You->>M: make up-ide IDE="tenant-admin"
  M->>T: look up each service in IDE=
  T-->>M: tenant-admin: port 8090, setting TENANT_ADMIN_URI
  M->>D: stop and remove the tenant-admin, web-clinic, web-platform containers
  M->>D: start the core: postgres, rabbitmq, keycloak, mailpit (as make up)
  M->>M: Docker list = all services minus IDE= minus the web apps
  M->>D: build and start the Docker list
  M->>D: gateway: TENANT_ADMIN_URI, WEB_CLINIC_URI, WEB_PLATFORM_URI → host.docker.internal, timeout 10m, higher rate limit before login
  M-->>You: "Now start tenant-admin in your IDE (port 8090), and the web app"
```

1. **You run it**, naming the services for your IDE. `IDE=` may be empty: then only the
   web apps leave Docker.
2. **It looks up each service in `IDE=`** in the service table. An unknown name stops
   it with an error listing the valid names, before anything changes.
3. **The table gives** the service's port and gateway setting.
4. **It stops and removes the containers** of the services in `IDE=` and of the web
   apps, so each one runs in exactly one place.
5. **It runs `make up-apps` for the rest:** the core, exactly as `make up` does (checks,
   secrets, RabbitMQ users, postgres, RabbitMQ, Keycloak, Mailpit, the realm), then
   builds and starts the Docker list: every app **minus** the ones in `IDE=` **minus**
   the web apps.
6. **The gateway gets** the addresses of the IDE services and the web apps pointing at
   `host.docker.internal`, a 10-minute response timeout, and a higher rate limit before
   login (2000 at once, 1000 per second, per IP) for the dev servers' many files.
7. **It tells you** what to start in your IDEs, and on which ports.

`make up-apps` afterwards puts everything back in Docker: it starts every app again and
recreates the gateway with the container addresses and the 10-second timeout.

## One request, start to end

A doctor opens the admin page in the clinic app, with `IDE="tenant-admin"`:

```mermaid
sequenceDiagram
  autonumber
  participant B as Browser
  participant GW as gateway (Docker)
  participant WEB as web app (VS Code :4200)
  participant TA as tenant-admin (IntelliJ :8090)
  participant PG as postgres (Docker)

  B->>GW: GET app.localhost:8080/
  GW->>WEB: host.docker.internal:4200
  WEB-->>B: the app's page (through the gateway)
  B->>GW: GET app.localhost:8080/api/v1/admin/… + token
  GW->>GW: check the token and the role
  GW->>TA: host.docker.internal:8090
  Note over TA: your breakpoint stops here
  TA->>PG: 127.0.0.1:5432
  PG-->>TA: rows
  TA-->>GW: response
  GW-->>B: response
```

1. **The browser asks for the app**, at the same address as always.
2. **The gateway looks in its address book** and sends it to VS Code's dev server on
   your computer.
3. **The page comes back** to the browser through the gateway.
4. **The app calls the API**, again at `app.localhost:8080`, with the user's token.
5. **The gateway checks the token and role**, exactly as in the full stack.
6. **The gateway sends it on** to tenant-admin in IntelliJ, because tenant-admin is in
   `IDE=`.
7. **Your breakpoint stops it.** Look at the variables, step through the code.
8. **tenant-admin queries the database** through the published port.
9. **The rows come back.**
10. **tenant-admin answers** the gateway.
11. **The gateway answers** the browser.

A request for a service **not** in `IDE=` goes from the gateway to its container, as
today. Login works as always: the browser goes to Keycloak at `127.0.0.1:8180` and
comes back to `app.localhost:8080`.

## What changes, what doesn't

| | Full stack (`make up-apps`) | IDE mode (`make up-ide IDE="…"`) |
|---|---|---|
| postgres, rabbitmq, keycloak, mailpit | Docker | Docker, unchanged |
| gateway | Docker | Docker, with a different address book |
| Services in `IDE=` | Docker | **Your IDE**, on their table port |
| Services not in `IDE=` | Docker | Docker, unchanged |
| Web app | Docker | **VS Code**, ports 4200 and 4201 |
| Address in the browser | `http://app.localhost:8080` | `http://app.localhost:8080`, unchanged |
| Login, users, Keycloak realm | | Unchanged |
| Code of the services and web app | | Unchanged: only settings differ |
| After a code change | Rebuild: `make up-apps` | Your IDE reloads it |

## Your day in IDE mode

0. **`make doctor` first.** Ports 5432 and 8180 must be free, or used by this stack.
   If not, stop what holds them: a PostgreSQL installed on your computer (5432), the
   `clingrove-keycloak-ci` container (8180, `docker stop clingrove-keycloak-ci`).
   **Never move Docker's postgres port**: `make ide-env` always prints `127.0.0.1:5432`,
   so your IDE service would silently talk to the other postgres.
1. **Start Docker's part:** `make up-ide IDE="tenant-admin"`.
2. **IntelliJ, once per service:** create the run configuration, see
   [IntelliJ](#intellij-the-run-configuration) below.
3. **IntelliJ:** run or debug tenant-admin with that run configuration.
4. **VS Code:** open `clingrove-web`, and run `npm run start:clinic` (platform:
   `npm run start:platform`), see [VS Code](#vs-code-the-web-app).
5. **Check the wiring:** `make test-ide`.
6. **Browser:** open `http://app.localhost:8080` and log in as a
   [dev user](../identity/dev-users.md), as usual.
7. **Edit code.** IntelliJ and VS Code reload it, within the
   [HotSwap limits](#run-or-debug-and-what-reloads).
8. **Switching services**, e.g. to patient: stop tenant-admin in IntelliJ, then
   `make up-ide IDE="patient"`. tenant-admin moves back into Docker, patient moves out.
9. **Back to the full stack:** see [Back to make up-apps](#back-to-make-up-apps).
10. **Done for the day:** stop the apps in your IDEs, then `make down`.

`make test-e3` needs the full stack: in IDE mode it stops at once with "run make
up-apps first", because its check 12 expects the gateway's 10-second timeout.

If a service in `IDE=` isn't running in your IDE, requests for it get **503** from the
gateway: nothing listens on that port. Start it, and the next request works.

### Checking it: make test-ide

`make test-ide` checks the wiring of a running IDE mode. It changes nothing.

| Check | Passes when |
|---|---|
| IDE mode | The gateway sends the web apps to `host.docker.internal:4200` and `:4201`, timeout 10m |
| Web apps | No `web-clinic` or `web-platform` container exists |
| Each service in `config/ide-services.txt` | In `IDE=`: the gateway has `http://host.docker.internal:<its port>` and no container exists. Not in `IDE=`: its container runs. In neither `IDE=` nor `APPS_SERVICES` (patient today): `SKIP`, since nothing starts it |
| `make ide-env` | Shows no secret value (only the secret's file name is reported if it does), prints the table's ports, and `CLINGROVE_SECRETS_DIR` exists |
| Admin route | `app.localhost:8080/api/v1/admin/centers` answers 2xx, 401 or 403 when tenant-admin runs, 503 when it's in `IDE=` but not started |

Outside IDE mode it stops at once: "the stack is not in IDE mode".

### IntelliJ: the run configuration

Once per service. The run configuration keeps the settings, so you paste them once.

1. Open the service's repo, e.g. `clingrove-tenant-admin`, in IntelliJ.
2. **Run → Edit Configurations… → + → Spring Boot** (or **Application**, with the
   `main` class, e.g. `TenantAdminApplication`). Name it `tenant-admin (IDE mode)`.
3. **JDK:** 21.
4. In this repo, run `make ide-env s=tenant-admin` and copy the output.
5. **Environment variables:** click the field's icon, then **Paste**. IntelliJ reads one
   `KEY=value` per line.
6. **Active profiles:** leave empty. The settings come from the environment.
7. **OK.**

The secrets folder is a path, not passwords. If you move the `clingrove-infra` folder,
paste again.

### Run or Debug, and what reloads

| Button | Use it when | Breakpoints |
|---|---|---|
| **Run** | You only need the service up | Ignored |
| **Debug** | You want to stop in the code | Stop the request. The gateway waits up to 10 minutes |

In **Debug**, **Build → Build Project** (Ctrl+F9) reloads changed classes without a
restart (HotSwap). It has limits:

| Change | Reloads? |
|---|---|
| Code inside an existing method | Yes |
| A new method, field or class, or a changed signature | No: restart the service |
| A new or changed Spring bean, `@Configuration` or annotation | No: restart |
| `application.yml` or a Flyway migration | No: restart |
| Dependencies in `build.gradle` | No: reload Gradle, then restart |

A restart takes seconds; Docker isn't touched.

### VS Code: the web app

1. Open the `clingrove-web` folder.
2. First time, or after a `package.json` change: `npm ci` in the terminal.
3. `npm run start:clinic` (port 4200); for the platform app, `npm run start:platform`
   (port 4201), in a second terminal.
4. Open `http://app.localhost:8080` (platform: `http://platform.localhost:8080`), not
   `localhost:4200`: the gateway serves the page and the API on one address, as in
   production.
5. Saving a file reloads the page. Stop with Ctrl+C.

To debug the web app, use the browser's developer tools (F12), or VS Code's
**JavaScript Debug Terminal**.

### Back to make up-apps

1. Stop the services in IntelliJ, and the dev servers in VS Code (Ctrl+C).
2. `make up-apps`. It builds and starts every app in Docker again, and recreates the
   gateway with the container addresses and the 10-second timeout.
3. `make test-e3` works again.

Changes you made in IDE mode are in the image only after this `make up-apps`.

### Windows, macOS, Linux

| | Windows | macOS | Linux |
|---|---|---|---|
| `host.docker.internal` | Docker Desktop knows it | Docker Desktop knows it | `extra_hosts` in `compose.yml` adds it |
| Firewall | Windows asks once to let Java and Node through: allow private networks | Usually no question | If `ufw` is on, allow the Docker network to reach 8090 and up, 4200, 4201 |
| `make` | In **Git Bash**. PowerShell and cmd find WSL's `bash` first and fail, see [Which terminal on Windows](#which-terminal-on-windows) | Terminal | Terminal |
| `CLINGROVE_SECRETS_DIR` | `C:/…` with forward slashes, works as is | `/Users/…` | `/home/…` |
| A native postgres on 5432 | Services → `postgresql-x64-…` → Stop | `brew services stop postgresql` | `sudo systemctl stop postgresql` |
| Dev server not reachable from Docker | — | — | Dev servers must listen on all addresses, not only `127.0.0.1`. The `clingrove-web` scripts already do (CLG-147) |

## Adding a new service, e.g. patient

patient is onboarded (its line is in `config/ide-services.txt`). These four steps are
what made it work in IDE mode, and what any new service needs:

1. **`compose.yml`:** add patient as an app, in the `apps` profile, like any new app
   (see [Gateway: How a new app joins](../gateway/new-app.md)).
2. **`config/ide-services.txt`:** add one line: `patient 8092 8093 PATIENT_URI`.
3. **Gateway repo:** give patient's route its address from a setting,
   `${PATIENT_URI:http://patient:8080}`, the same pattern as tenant-admin. In
   `compose.yml`, pass it to the gateway the same way:
   `PATIENT_URI: ${PATIENT_URI:-http://patient:8080}`.
4. **Only if patient needs extra, non-secret settings:** add `config/ide/patient.env`.
   Its secrets come from `CLINGROVE_SECRETS_DIR`, like tenant-admin's.

Then `make up-ide IDE="patient"` works.

The full checklist, the patient example as it is now, the checks and the traps:
[A new service in IDE mode](ide-new-service.md).

## Why the gateway stays in Docker

It could run in an IDE too, or be skipped, but keeping it in Docker means:

- **The browser address doesn't change.** Keycloak only sends users back to
  `app.localhost:8080`, so login keeps working without touching the realm.
- **The web app keeps calling `/api` on its own address**, as it does in every
  environment, with no special dev setting.
- **The security checks stay on**: token, roles, the organisation header, the per-user
  rate limit. Only the rate limit before login is raised, for the dev servers' files.
  What you test in IDE mode behaves like the real stack.

## Later: services calling each other

The two fixes cover the gateway calling services, and services calling the core.
Today services talk to each other only through RabbitMQ, which is part of the core, so
nothing more is needed.

If one day a service calls **another service directly** over HTTP, e.g. patient asking
tenant-admin, that call can cross the Docker/IDE border too, and needs the same
treatment: an address setting with a default, set by `make up-ide` from the service
table.

## Decisions and open points

| Point | Why |
|---|---|
| The web dev server may refuse the gateway's requests ("host not allowed") | **Done in CLG-147:** the dev servers allow `host.docker.internal` (`allowedHosts` in `angular.json`) |
| Live reload goes through the gateway | The page opens its live-reload WebSocket at `ws://app.localhost:8080`, through the gateway; it should pass, to be tested in CLG-147. If the gateway doesn't pass it, the page falls back to `ws://localhost:4200`, which the CSP blocks: live reload stops, the app keeps working, refresh with F5 until a gateway task fixes it |
| The gateway's CSP applies to the dev server's pages | **Decided: it stays exactly as in production.** No `localhost:4200`/`4201`, no `'unsafe-eval'`, no dev-only CSP setting, so your laptop shows the same CSP problems the real stack would. A CSP error found in IDE mode is fixed in the app or the gateway, never by loosening the CSP for dev |
| The gateway's 10-second timeout vs breakpoints | **Done: `make up-ide` raises it to 10 minutes** (CLG-148), see [Fix 1](#fix-1-the-gateways-address-book). Checked by hand: a request held 2 minutes still gets its answer. `make up-apps` keeps 10s. Security checks stay as in production |
| Another postgres on port 5432 | **Decided: documented, no code change.** A service in your IDE reaches postgres at `127.0.0.1:5432`. If a postgres installed on your computer holds 5432, `make up-ide` fails ("port already allocated"); if Docker's postgres is moved to another port, the IDE service silently connects to the wrong postgres. Run `make doctor` first and stop the other postgres; never move Docker's postgres port in IDE mode (CLG-149) |
| The gateway's rate limit on page loads | **Done: `make up-ide` raises the limit before login to 2000 at once, 1000 per second, per IP.** A dev-server page load fetches hundreds of unbundled files and got 429 at 20 and 10/s. Set from `compose.yml` (`CLINGROVE_RATELIMIT_ANONYMOUS_*`), no gateway code change. `make up-apps` keeps 20 and 10; the per-user limit is never changed, so `make test-e3` check 10 is unaffected. Checked: 300 parallel requests through the gateway, all 200 |
| The gateway waits for echo-stub before starting | echo-stub stays in Docker in IDE mode: it's small, and `make test-e3` keeps working |
| Windows Firewall | May ask once to let Docker reach Java and Node on your computer |
| tenant-admin's secret files | **Done in CLG-150:** tenant-admin reads every secret from `CLINGROVE_SECRETS_DIR`, so it needs no `config/ide/tenant-admin.env` |
