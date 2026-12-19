# make

What `make` is, who runs it, how to read a shortcut, and the ones you'll use most.
Part of the [clingrove-infra docs](../overview.md).

## Pages in this folder

| Page | What's in it |
|---|---|
| [Overview](README.md) (this page) | What `make` and the `Makefile` are, the main shortcuts, and profiles |
| [Reference](reference.md) | Every shortcut, the settings you can change, and which shortcuts run which |

## On this page

- [What they are](#what-they-are)
- [Who starts make](#who-starts-make)
- [Why the repo uses it](#why-the-repo-uses-it)
- [How to read one shortcut](#how-to-read-one-shortcut)
- [The main shortcuts](#the-main-shortcuts)
- [Profiles: which containers a shortcut reaches](#profiles-which-containers-a-shortcut-reaches)

## What they are

- **`make`** is a program you run in the terminal.
- **`Makefile`** is a text file in this repo. It holds a list of **shortcuts**, each with
  a name and the commands it stands for.
- **`make up`** means: find the shortcut named `up` in the `Makefile` and run its
  commands, in order. If one command fails, `make` stops there.

That's all `make` does in this repo. It doesn't run the containers itself; Docker
Compose does. `make` just types the long commands for you, in the right order.

## Who starts make

**You do, by hand.** `make` never starts on its own. It runs only when someone types a
`make` command in a terminal. It runs the commands, then exits; it doesn't keep running
in the background.

Two kinds of "someone" run it:

| Who | Where | Example |
|---|---|---|
| **You** | A terminal in `clingrove-infra` on your machine | `make up-apps` |
| **CI** | GitHub's servers, from `.github/workflows/ci.yml`, when the workflow is triggered (usually on a push or pull request) | `make init`, `make lint`, `make test-db`, `make up-apps APPS_SERVICES="gateway echo-stub"`, `make test-e3` |

Nothing else starts `make`. It doesn't run when your computer starts, and neither Docker
nor any container calls it.

**Containers can come back without `make`.** Most services in `compose.yml` have
`restart: unless-stopped`. If you restart your computer or Docker Desktop without
having run `make down`, Docker starts those containers again by itself. That's Docker,
not `make`, so none of `make`'s preparation runs: no secret check, no new RabbitMQ users
file, no realm reload. That's fine unless you changed something since; if you did, run
`make up` again.

In short: `make` is the button you press. Docker keeps things running between presses.

## Why the repo uses it

Starting the stack by hand takes several commands in a fixed order. `make up` turns
them into one word. This is what runs when you type it:

1. Check that every secret file exists (`secrets/`).
2. Build the RabbitMQ users file (`generated/rabbitmq-definitions.json`).
3. Check that the sibling repo `../clingrove-keycloak` is cloned.
4. `docker compose up -d --wait postgres rabbitmq keycloak mailpit`: start four
   containers and wait until they're healthy.
5. `docker compose run --rm keycloak-config`: load the login realm into Keycloak.

## How to read one shortcut

This is the `up` shortcut from the `Makefile`, slightly simplified:

```make
up: rabbit-definitions check-keycloak-repo
	docker compose up -d --wait postgres rabbitmq keycloak mailpit
	make kc-apply
```

| Part | Meaning |
|---|---|
| `up:` | The shortcut's name. You type `make up`. |
| `rabbit-definitions check-keycloak-repo` | Other shortcuts to run **first**. |
| Indented lines | The commands of `up` itself, run one after another. |

The real file writes `$(COMPOSE)` instead of `docker compose`. `$(COMPOSE)` is a
variable defined at the top of the `Makefile`, so the command is written only once.

## The main shortcuts

Type `make` alone to print **every** shortcut with a one-line description. These are
the ones you'll use most:

| You type | What it does |
|---|---|
| `make doctor` | Checks your tools, that Docker is running and that the ports are free. Changes nothing. |
| `make init` | Creates any missing secret files in `secrets/` |
| `make up` | Starts postgres, rabbitmq, keycloak and mailpit, and loads the login realm |
| `make up-obs` | Same as `up`, plus logging: Loki, Alloy and Grafana (`127.0.0.1:3000`) |
| `make up-apps` | Same as `up`, then builds and starts gateway, echo-stub and tenant-admin (`127.0.0.1:8080`) |
| `make redeploy s="<service> ..."` | Rebuilds and restarts only the apps you name, e.g. `make redeploy s="patient"` after merging a fix. `PULL=1` pulls their repo first. |
| `make test` | Checks the running stack: database, Keycloak, realm, email |
| `make test-e3` | End-to-end check through the gateway (after `up-apps`) |
| `make ps` | Shows which containers are running and healthy |
| `make logs s=<service>` | Follows one service's logs, e.g. `make logs s=keycloak`. Stop with Ctrl+C. |
| `make down` | Stops everything. Data is kept. |
| `make reset` | Stops everything and **deletes all data** (asks first). `secrets/` is kept. |

**Typical first run:** `make doctor` → `make init` → `make up-apps` → `make test`.

## Profiles: which containers a shortcut reaches

A **profile** isn't a `make` feature. It belongs to **Docker Compose**: a label on a
service in `compose.yml` that means *"don't start me unless this group is asked for"*.
`make` only passes the profile on to `docker compose`.

**The three groups in `compose.yml`:**

| In `compose.yml` | Services | Started by |
|---|---|---|
| No `profiles:` line | postgres, rabbitmq, keycloak, mailpit | Always: `make up` |
| `profiles: [observability]` | loki, alloy, grafana | Only with `--profile observability`: `make up-obs` |
| `profiles: [apps]` | gateway, echo-stub, tenant-admin | Only with `--profile apps`: `make up-apps` |

For example:

```yaml
  grafana:
    profiles: [observability]   # skipped unless --profile observability
```

keycloak-config has no profile either, but `make up` never starts it: `make up` names
the four services it starts, and keycloak-config runs only through `make kc-apply`.

**How `make` asks for a profile.** The top of the `Makefile` sets three versions of the
Compose command:

```make
COMPOSE      := docker compose
COMPOSE_ALL  := $(COMPOSE) --profile observability --profile apps
COMPOSE_APPS := $(COMPOSE) --profile apps
```

Each shortcut uses one of them:

| Uses | Shortcuts | So it reaches |
|---|---|---|
| `$(COMPOSE)`, no profile | `up`, `kc-apply`, `psql`, `db-bootstrap`, `config` | The core services only |
| `$(COMPOSE_APPS)` | `up-apps`, `down-apps`, `logs-apps` | The core services and the apps |
| `$(COMPOSE_ALL)` | `up-obs`, `down`, `reset`, `logs`, `ps` | Every service, in every group |

Two things to notice:

- **`up-obs` switches on both profiles, but starts only the logs group.** It names the
  services to start (`… loki alloy grafana`), so the apps stay off.
- **`down`, `reset`, `logs` and `ps` switch on both profiles** because Compose only sees
  the services of the profiles you name. A plain `docker compose down` would leave
  grafana or the gateway running, and a plain `docker compose ps` wouldn't list them.

**Why profiles at all:** most days you need only the core services. Logs and apps cost
memory and build time, so they start only when you ask.

**Typing Compose yourself?** Add the same profile, or Compose won't see those services:

```text
docker compose --profile apps logs gateway
docker compose --profile observability restart grafana
```

