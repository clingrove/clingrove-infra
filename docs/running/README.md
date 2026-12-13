# Running the Clingrove stack locally

How to set up and start the Clingrove stack on your machine, from an empty machine to a
request served. You do it with [make](../make/README.md). Part of the
[clingrove-infra docs](../overview.md).

## Pages in this folder

| Page | What's in it |
|---|---|
| [From clone to running](README.md) (this page) | Install, clone, `make up-apps` step by step, one request, stop and start |
| [After it's running](after.md) | Check it works, and what to run after a `git pull` |
| [Services in your IDE](ide.md) | `make up-ide`: choose which services run in IntelliJ, with the web app in VS Code and the rest in Docker |
| [Run a service in IntelliJ](ide-run-service.md) | Step by step, from a fresh clone to a breakpoint, for any onboarded service; per-service notes (patient: OCR) |

**Adding a new service** (onboarding it in every repo, IDE mode included) isn't about
running: it's in [Services: Adding a business service](../services/new-service.md).

## On this page

- [From clone to running](#from-clone-to-running)
  - [1. Once per machine](#1-once-per-machine)
  - [2. `make up-apps`: set up and start](#2-make-up-apps-set-up-and-start)
    - [a. Check and prepare](#a-check-and-prepare)
    - [b. Data and messaging](#b-data-and-messaging)
    - [c. Login](#c-login)
    - [d. Apps](#d-apps)
  - [3. Running: one request](#3-running-one-request)
  - [4. Stop and start again](#4-stop-and-start-again)

## From clone to running

The whole life of the stack, from an empty machine to a request served, then stopped
and started again.

### 1. Once per machine

```mermaid
sequenceDiagram
  actor You
  participant G as git
  participant M as make
  participant D as Docker
  participant S as secrets/

  You->>G: clone the 4 repos side by side
  You->>M: make doctor
  M->>D: is Docker with Compose v2 there? are the ports free?
  M-->>You: OK or what to fix (nothing is changed)
  You->>M: make init
  M->>M: read secrets.manifest
  M->>S: write a random file for each missing name
  M-->>You: secrets ready (existing files kept)
```

**Install first.** `make doctor` checks most of these, but it can't install them:

| Tool | Why | Windows |
|---|---|---|
| Docker Desktop (with Compose v2) | Runs every container. **It must be running** before any `make` command that starts something. | Install from docker.com, then start it |
| `make` | Runs the shortcuts | `winget install ezwinports.make` |
| Git for Windows (includes Git Bash and `openssl`) | Cloning, and the shell the `Makefile` and scripts run in | Install from git-scm.com |
| `jq` | Used by the test scripts | `winget install jqlang.jq` |
| `curl` | Used by the test scripts | Included in Windows 10 and later |
| Java 21 | Gradle builds the apps in `make up-apps` | Any JDK 21 |
| A GitHub token with `read:packages` | Gradle downloads Clingrove libraries from GitHub Packages in `make up-apps` | See below |

The GitHub token goes in `C:\Users\<you>\.gradle\gradle.properties` (on Linux and macOS:
`~/.gradle/gradle.properties`). Use a classic personal access token with the
`read:packages` scope:

```properties
gpr.user=<your GitHub user name>
gpr.key=<your token>
```

Without it, `make up` works but `make up-apps` fails while building. The gateway's
README has the details.

Clone the four repos side by side. The `Makefile` expects them next to this one.

```text
clingrove/
├── clingrove-infra          this repo: compose.yml, Makefile, config/, db/, scripts/
├── clingrove-keycloak       login realm files (realm/base, realm/dev)
├── clingrove-api-gateway    gateway + dev echo-stub
└── clingrove-tenant-admin   first business service
```

| Step | What happens |
|---|---|
| `make doctor` | Checks the tools and that the ports are free. Changes nothing. |
| `make init` | Reads `secrets.manifest` and writes one random password or key file per name into `secrets/`. Later runs only add new names. |

### 2. `make up-apps`: set up and start

One command, four parts. Each part below says what happens in a few lines. The
**How it works** links lead to the details.

```mermaid
sequenceDiagram
  actor You
  participant M as make
  participant P as postgres
  participant R as rabbitmq
  participant K as keycloak
  participant KC as keycloak-config
  participant A as apps

  You->>M: make up-apps
  Note over M: a. Check and prepare:<br/>repos, secrets, RabbitMQ users file
  Note over M,R: b. Data and messaging
  M->>P: start
  alt empty volume (first start)
    P->>P: database setup: databases, logins, grants
  end
  M->>R: start
  R->>R: load users, vhost, permissions
  Note over M,KC: c. Login
  P-->>K: healthy, so keycloak can start
  K->>P: create or reuse its tables
  M->>KC: kc-apply
  KC->>K: load the realm
  KC-->>M: done, container exits
  Note over M,A: d. Apps
  M->>A: build jars and images, then start
  A-->>You: gateway answers on 127.0.0.1:8080
```

#### a. Check and prepare

Nothing starts yet. `make` checks that everything the containers need is there, and
writes one file. Any failed check stops it with a message saying what to do.

```text
check-gateway-repo        is ../clingrove-api-gateway there?    (no → stop: clone it)
check-tenant-admin-repo   is ../clingrove-tenant-admin there?   (no → stop: clone it)
check-secrets             are all password files there?         (no → stop: run make init)
rabbit-definitions        write the RabbitMQ users file from the mq_* passwords
check-keycloak-repo       is ../clingrove-keycloak there?       (no → stop: clone it)
```

How it works → [Secrets](../secrets/README.md), [Messaging](../messaging/README.md)

#### b. Data and messaging

Compose starts the two containers every service depends on, and waits until they're
healthy.

| Container | First start (empty volume) | Every later start |
|---|---|---|
| `postgres` | Runs the database setup (`db/bootstrap.sh`): one database per service in `db/services.txt` plus `keycloak`, each service's logins with passwords from `secrets/`, and their rights | Skips the setup: everything is already saved in the `clingrove_pgdata` volume |
| `rabbitmq` | Loads the users file from step a: users, vhost `clingrove`, permissions | Loads it again, so a changed file applies |

How it works → [Database](../database/setup.md#how-the-databases-and-logins-are-created) (the database setup),
[Messaging](../messaging/README.md)

#### c. Login

1. `keycloak` waits for a healthy postgres, then creates its own tables in the
   `keycloak` database (or reuses them on later starts).
2. `mailpit` starts too. It catches every email Keycloak sends, e.g. password resets.
3. Keycloak is empty at this point. Once it's healthy, `make` runs `kc-apply`: the
   one-shot `keycloak-config` container loads the **realm** (the Clingrove login setup:
   clients, roles, login flows and, in dev, test users) from `../clingrove-keycloak`,
   then exits.

How it works → [Identity](../identity/realm.md#the-realm)

#### d. Apps

1. Gradle builds the jars in the sibling repos, then Docker builds the images. This needs
   Java 21 and the GitHub token from [Once per machine](#1-once-per-machine).
2. Compose starts `echo-stub`, `tenant-admin` and `gateway`. Each waits until the
   containers it needs are healthy.
3. The gateway answers on `127.0.0.1:8080`. The stack is ready.

How it works → [Gateway and apps](../gateway/apps.md#building-and-starting-the-apps)

### 3. Running: one request

```mermaid
sequenceDiagram
  actor B as Browser
  participant K as keycloak (8180)
  participant G as gateway (8080)
  participant T as tenant-admin
  participant P as postgres
  participant R as rabbitmq

  B->>K: log in
  K-->>B: token
  B->>G: request + token
  G->>K: get the signing keys (internal network, cached)
  G->>G: check the token and the role
  G->>T: forward the request
  T->>P: read or write (only that organisation's rows)
  T->>R: publish an event (when something changed)
  T-->>G: response
  G-->>B: response
```

With `make up-obs`, Alloy also collects every container's logs into Loki, and you read
them in Grafana on `127.0.0.1:3000`.

### 4. Stop and start again

```mermaid
sequenceDiagram
  actor You
  participant M as make
  participant D as docker compose
  participant V as volumes
  participant S as secrets/

  alt make down
    You->>M: make down
    M->>D: stop and remove all containers
    Note over V: kept
  else make reset
    You->>M: make reset
    M-->>You: type yes to continue
    You->>M: yes
    M->>D: stop and remove containers and volumes
    D->>V: delete
  end
  Note over S: always kept, so passwords stay the same
  You->>M: make up-apps
  alt volumes kept
    M->>D: start, the database bootstrap is skipped
  else volumes deleted
    M->>D: start as new, from step 2b (database setup again)
  end
  Note over M,D: RabbitMQ users and the realm are applied again either way
```

| Commands | Effect |
|---|---|
| `make down`, then `make up-apps` | Data is kept, so the database bootstrap doesn't run again. RabbitMQ users and the realm are applied again. |
| `make reset`, then `make up-apps` | Volumes are deleted, so everything starts from step 2b as if new. `secrets/` is kept, so the passwords stay the same. |
