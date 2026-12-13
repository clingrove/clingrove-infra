# clingrove-infra docs: overview

The starting point of the docs. The big picture: what Clingrove is, what this repo does,
which repos work together and what runs where. Every other doc is in a folder, and this
page routes to all of them.

**Contents**

- [Where to start](#where-to-start)
- [Clingrove and this repo](#clingrove-and-this-repo)
- [The repos](#the-repos)
- [What runs](#what-runs)
- [Architecture](#architecture)
- [Three profiles](#three-profiles)
- [Secrets: shared by every group](#secrets-shared-by-every-group)
- [Rules the stack follows](#rules-the-stack-follows)
- [All docs](#all-docs)
- [Reading order for newcomers](#reading-order-for-newcomers)

## Where to start

Find the line that describes you, and follow it from left to right.

| You are… | 1. Start with | 2. Then |
|---|---|---|
| **New here** | The rest of this page: the big picture | [Running the stack](running/README.md), then [Services](services/README.md) |
| **Setting up your machine** | [Running the stack](running/README.md): install, clone, `make up-apps` | [After it's running](running/after.md): check that it works |
| **Stuck on an error** | [Troubleshooting](troubleshooting/README.md): find your message | The folder of the part that fails, from [All docs](#all-docs) |
| **Looking for a command** | [The main shortcuts](make/README.md#the-main-shortcuts) | [Every shortcut](make/reference.md), if it isn't there |
| **Working on one part** (database, RabbitMQ, Keycloak, gateway, secrets) | That part's folder, from [All docs](#all-docs) | Its `README.md` first, then its other pages |
| **Doing a common task** (change a password, add a secret…) | [How-to](how-to/README.md): the recipe | The page it links to, for why |
| **Adding a business service** | [Services: Adding a business service](services/new-service.md): every repo, in order | [Run a service in IntelliJ](running/ide-run-service.md) |
| **Stuck on a word** | [Glossary](glossary/README.md) | The page it links to |

Not sure? Start with the first line.

## Clingrove and this repo

**Clingrove** is a multi-tenant EMR (electronic medical record) system built from
Spring Boot services. Each organisation (tenant) sees only its own data.

**clingrove-infra**, this repo, runs everything those services need on a developer's
machine: a database, a message broker, a login server, a gateway, logging, and the
services themselves. It holds **no business code**. It describes the stack:

| File or folder | What it holds |
|---|---|
| `compose.yml` | Every container: image, ports, networks, secrets, start order |
| `Makefile` | The shortcuts you type: `make up`, `make test`, … |
| `config/` | Settings files mounted into containers (RabbitMQ, Keycloak, Loki, Alloy, Grafana) |
| `db/` | The database setup: the service list and the script that creates databases and logins |
| `scripts/` | Helper scripts: create secrets, write the RabbitMQ users file, check tools, the E3 test |
| `tests/` | Test scripts run against the running stack |
| `secrets.manifest` | The **names** of all passwords and keys. The values are made on each machine. |

## The repos

clingrove-infra works with sibling repos, cloned side by side:

```text
clingrove/
├── clingrove-infra          this repo: the stack
├── clingrove-keycloak       the login setup (realm): clients, roles, dev users
├── clingrove-api-gateway    the gateway, plus the dev test service echo-stub
└── clingrove-tenant-admin   the first business service
```

| Repo | Used by this repo for | Needed for |
|---|---|---|
| `clingrove-keycloak` | Its `realm/` files are loaded into Keycloak by `make kc-apply` | `make up` |
| `clingrove-api-gateway` | Built into the `gateway` and `echo-stub` images | `make up-apps` |
| `clingrove-tenant-admin` | Built into the `tenant-admin` image, unless a published image is used | `make up-apps` |

More business services (patient, scheduling, clinical, billing, …) will join the same
way. Their databases and RabbitMQ users already exist, listed in `db/services.txt`.

## What runs

| Group | Containers | What for |
|---|---|---|
| Database | `postgres` | One database per service, plus Keycloak's |
| Messaging (RabbitMQ) | `rabbitmq` | Events between services |
| Login (Keycloak) | `keycloak`, `keycloak-config` (runs once and exits), `mailpit` (dev only) | Logging in, tokens, roles; Mailpit catches Keycloak's emails |
| Gateway | `gateway`, `echo-stub` (dev only) | The single entry point for browsers and tools; echo-stub is a test service behind it |
| Logs | `loki`, `alloy`, `grafana` | Collecting and reading every container's logs |
| Business services | `tenant-admin` | Organisations, centres, doctors, admin logins |

[Services](services/README.md) describes each one: ports, dependencies, files and shortcuts.

## Architecture

Everything runs in Docker on your machine. The numbered arrows follow one request from
start to end; the numbers next to the names are the ports you can open.

```mermaid
flowchart LR
  you(["You<br/>browser or tool"])

  subgraph stack["Docker on your machine (project clingrove)"]
    keycloak["keycloak<br/>:8180"]
    gateway["gateway<br/>:8080"]
    tenant["tenant-admin"]
    echo["echo-stub"]
    postgres[("postgres<br/>:5432")]
    rabbitmq["rabbitmq<br/>:5672 · :15672"]
    mailpit["mailpit<br/>:8025"]
    alloy["alloy"]
    loki["loki"]
    grafana["grafana<br/>:3000"]
  end

  you ==>|"1. log in, get a token"| keycloak
  you ==>|"2. request + token"| gateway
  gateway ==>|"3. check the token"| keycloak
  gateway ==>|"4. forward"| tenant
  tenant ==>|"5. read / write rows"| postgres
  tenant ==>|"6. publish an event"| rabbitmq

  gateway -->|"test calls"| echo
  keycloak -->|"store its data"| postgres
  keycloak -->|"send emails"| mailpit
  alloy -->|"push logs"| loki
  grafana -->|"query logs"| loki
  you -->|"read logs"| grafana

  classDef core fill:#dbe7fb,stroke:#3b6db3,color:#111
  classDef apps fill:#d9f0df,stroke:#2f8a4a,color:#111
  classDef obs fill:#fbe9cc,stroke:#b07a1e,color:#111
  class postgres,rabbitmq,keycloak,mailpit core
  class gateway,tenant,echo apps
  class alloy,loki,grafana obs
```

How a request flows (the thick arrows):

1. You log in to **Keycloak** and get a **token**: proof of who you are and which roles
   you have.
2. You send the request, with the token, to the **gateway**.
3. The gateway checks the token with Keycloak's keys, and checks your role.
4. It forwards the request to the right service, here **tenant-admin**.
5. tenant-admin reads or writes its rows in **postgres**, only for your organisation.
6. When something changed, it publishes an event to **RabbitMQ** for other services.

Around it (the thin arrows): Keycloak keeps its data in postgres and sends emails to
Mailpit; Alloy collects every container's logs into Loki, and you read them in Grafana.
The colours show which `make` command starts each service: blue `make up`, green
`make up-apps`, orange `make up-obs`.

All ports are published on `127.0.0.1` only. Services without a port in the diagram are
reached only through the gateway. [Networking](networking/README.md) explains the two
networks, `edge` and `internal`.
[How the groups talk to each other](services/README.md#how-the-groups-talk-to-each-other)
in Services has the full map, grouped by role.

## Three profiles

Not everything starts every time. Compose **profiles** group the optional containers:

| Profile | Containers | Started by |
|---|---|---|
| (none) | postgres, rabbitmq, keycloak, mailpit; keycloak-config runs through `make kc-apply` | `make up` |
| `observability` | loki, alloy, grafana | `make up-obs` (adds them to the above) |
| `apps` | gateway, echo-stub, tenant-admin | `make up-apps` (adds them to the above) |

`make down` and `make reset` stop every profile. How each `make` shortcut picks its
profiles: [make: Profiles](make/README.md#profiles-which-containers-a-shortcut-reaches).

## Secrets: shared by every group

Almost every group needs passwords or keys. They all come from one place and work the
same way, so they have their own doc: [Secrets](secrets/README.md).

```text
secrets.manifest ──make init──▶ secrets/<name> ──compose.yml──▶ /run/secrets/<name> in each container
  (names, in git)                (values, on your machine only)     (only the containers allowed to read it)
```

| Group | Secrets it uses |
|---|---|
| Database | `postgres_password`, one `db_<login>` per database login |
| Messaging (RabbitMQ) | `mq_admin`, one `mq_<service>` per service |
| Login (Keycloak) | `kc_admin`, `db_keycloak`, `kc_dev_user_password`, `kc_tenant_admin_client_secret` |
| Gateway | none: it needs only Keycloak's public keys |
| Logs | `grafana_admin` |
| Business services | tenant-admin: its database and RabbitMQ passwords, its Keycloak client secret, two encryption keys |

[Secrets](secrets/README.md) explains how they're named, made, given to containers, read and
changed, following one secret from start to end.

## Rules the stack follows

- **Local only.** Every published port listens on `127.0.0.1`, never on the network.
- **No passwords in the repo.** Each machine makes its own with `make init`; containers
  read them as Docker secrets. See [Secrets](secrets/README.md).
- **One database per service**, each with its own logins that reach only that database.
- **No patient data in logs.** postgres logs only schema changes (`log_statement=ddl`),
  never data values.
- **Pinned images.** Every image has an exact version, never `latest`.
- **Dev setup.** Keycloak runs in dev mode without TLS, and emails go to Mailpit. Staging
  and production will differ.

## All docs

Every folder starts at its `README.md`.

| Folder | What's in it | Status |
|---|---|---|
| **Start here** | | |
| `overview.md` | This page: the big picture, and the way to every other doc | Ready |
| **Do it** | | |
| [`running/`](running/README.md) | From clone to running, step by step; checking it works; after a `git pull`; services in your IDE (make up-ide); run a service in IntelliJ step by step | Ready |
| [`make/`](make/README.md) | What `make` is, the main shortcuts, and a reference of all 32 | Ready |
| [`how-to/`](how-to/README.md) | Short recipes: find or change a password, add a service or a secret, reload the realm, follow a request | Ready |
| **Understand** | | |
| [`services/`](services/README.md) | Every container by group: image, port, what it waits for, files and shortcuts; adding a business service, the full checklist | Ready |
| [`secrets/`](secrets/README.md) | How passwords and keys are named, made, given to containers and changed | Ready |
| [`database/`](database/README.md) | One database per service, its three logins, the setup script, logging in | Ready |
| [`messaging/`](messaging/README.md) | RabbitMQ from zero; then users, vhost, how services log in | Ready |
| [`identity/`](identity/README.md) | Keycloak and logins from zero; then the realm, clients and roles, dev users, Mailpit | Ready |
| [`gateway/`](gateway/README.md) | The gateway, its routes, the apps behind it, how a new app joins | Ready |
| [`networking/`](networking/README.md) | Docker networks from zero; the `edge` and `internal` networks, published ports, `*.localhost` names | Ready |
| [`observability/`](observability/README.md) | Logs from zero; then Loki, Alloy and Grafana: collecting and reading logs, and the log rules | Ready |
| **Look up** | | |
| [`troubleshooting/`](troubleshooting/README.md) | Error messages, their cause and fix | Ready |
| [`scripts/`](scripts/README.md) | Every script: what it reads, writes and when it runs | Ready |
| [`testing/`](testing/README.md) | The stack tests, the 15 E3 checks, and the CI workflow | Ready |
| [`glossary/`](glossary/README.md) | The words used in these docs: container, volume, profile, realm, vhost… | Ready |
| **Records** | | |
| [`demos/`](demos/README.md) | The E2 and E3 demos, step by step, with results | Ready |

## Reading order for newcomers

1. **This page**: what the stack is.
2. **running/** and **make/**: get it running.
3. **services/**: what each container does.
4. **secrets/**, **database/**, **identity/**, **gateway/**, **messaging/**: one topic at
   a time, in the order a request uses them.
5. **networking/**, **observability/**, **scripts/**, **testing/**: the rest, when you
   need it.
6. **troubleshooting/**, **how-to/** and **glossary/**: keep them at hand.
