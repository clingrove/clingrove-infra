# Networking

How containers find each other, which ports you can reach from your machine, and the
addresses to open in a browser. Part of the [clingrove-infra docs](../overview.md).

New to Docker networks? Read [Docker basics](basics.md) first.

## Pages in this folder

| Page | What's in it |
|---|---|
| [Docker basics](basics.md) | From zero: container, network, names, published ports, one request start to end |
| [Overview](README.md) (this page) | This stack's two networks, its ports and addresses, and the two Keycloak addresses |

## On this page

- [Two ways in](#two-ways-in)
- [The two networks](#the-two-networks)
- [Ports on your machine](#ports-on-your-machine)
- [Addresses to open](#addresses-to-open)
- [How containers find each other](#how-containers-find-each-other)
- [One Keycloak, two addresses](#one-keycloak-two-addresses)
- [The platform address allow-list](#the-platform-address-allow-list)

## Two ways in

There are two kinds of address in the stack:

- **From your machine:** `127.0.0.1:<port>`, only for the ports `compose.yml` publishes.
- **Between containers:** `<service>:<port>` on a Docker network, e.g. `postgres:5432`.

The full list of addresses is in [Ports on your machine](#ports-on-your-machine).

## The two networks

Think of a network as a switch, and each container as a computer plugged into it with a
cable. A container can have cables into more than one switch.

```text
                 edge                              internal
           ┌──────────────┐                ┌──────────────────────┐
           │              │                │                      │
browser ──▶│      ●───────┼─── gateway ────┼───────●              │
           │              │                │         tenant-admin │
browser ──▶│      ●───────┼─── keycloak ───┼───────●  echo-stub   │
           │              │                │         postgres     │
           └──────────────┘                │         rabbitmq     │
                                           │         mailpit      │
                                           │         loki, …      │
                                           └──────────────────────┘
```

- **gateway and keycloak have two cables**, one into each network. They sit on the
  border: your browser reaches them on the `edge` side, and they reach the containers
  behind them on the `internal` side.
- **Every other container has one cable**, into `internal` only.
- **The networks decide which containers can talk to each other.** Your machine is a
  separate matter: it reaches a container only through a published port. In dev some
  are published for tools, e.g. postgres on `127.0.0.1:5432` for psql. The apps never
  are, so a browser reaches them only through the gateway. See
  [Ports on your machine](#ports-on-your-machine).

| Network | Who's on it | What it's for |
|---|---|---|
| `internal` | **Every** service | Containers talking to each other: services to postgres, RabbitMQ and Keycloak, the gateway to the apps, Alloy to Loki |
| `edge` | `gateway` and `keycloak` only | The two services that browsers talk to |

They are **two separate networks**: `edge` isn't part of `internal`, and nothing passes
from one to the other on its own. A container is on a network only if `compose.yml` lists
it under that service's `networks:`. `gateway` and `keycloak` list both, so each one is on
both networks at once. Every other service lists only `internal`.

**Why gateway and keycloak are on both.** Two containers can talk only if they share a
network. Each of the two faces the browser on `edge`, and needs `internal` to reach what
sits behind it:

| Service | Needs `internal` to |
|---|---|
| `gateway` | Forward requests to the apps (`tenant-admin`, `echo-stub`), which are on `internal` only, and fetch Keycloak's signing keys from `keycloak:8080` to check tokens |
| `keycloak` | Store its data in `postgres`, send email through `mailpit`, and be reached by the gateway, the apps and `keycloak-config` at `keycloak:8080` |

Docker names them `clingrove_internal` and `clingrove_edge`, from the project name.

In dev, both are ordinary Docker networks on your machine. Keeping the browser-facing
services on their own network now prepares for staging and production, where only
`edge` will face the outside.

## Ports on your machine

Every published port listens on **`127.0.0.1` only**: other machines on your network
can't reach the stack.

| Port | Service | What it is |
|---|---|---|
| 8080 | `gateway` | The web apps and the API: the only way in to the apps |
| 8180 | `keycloak` | Login pages and the admin console (inside the container: 8080) |
| 5432 | `postgres` | The database, for psql or a desktop tool |
| 5672 | `rabbitmq` | RabbitMQ for tools (AMQP) |
| 15672 | `rabbitmq` | RabbitMQ's management page |
| 8025 | `mailpit` | The page showing every email Keycloak sent |
| 3000 | `grafana` | Logs, after `make up-obs` |
| 12345 | `alloy` | Alloy's debug page, after `make up-obs` |

**Never published**, reachable only from other containers:

| Service | Internal address | Why it stays inside |
|---|---|---|
| `tenant-admin` | `tenant-admin:8080` | Apps are reached only through the gateway |
| `echo-stub` | `echo-stub:8080` | Same |
| `loki` | `loki:3100` | Only Alloy and Grafana talk to it |
| Any app's management port | `<app>:8081` | Health checks only |
| Keycloak's management port | `keycloak:9000` | Health checks only |
| Mailpit's SMTP | `mailpit:1025` | Only Keycloak sends mail |

`make doctor` checks that 5432, 5672, 15672, 8180 and 3000 are free before you start. If
one is taken, see [Troubleshooting](../troubleshooting/README.md#while-make-up-runs).

## Addresses to open

| What | Address | Needs |
|---|---|---|
| Clinic web app | <http://app.localhost:8080> | `make up-apps` |
| Platform web app (Super Users) | <http://platform.localhost:8080> | `make up-apps` |
| API | `http://app.localhost:8080/api/…` or `http://platform.localhost:8080/api/…` | `make up-apps` |
| Keycloak | <http://127.0.0.1:8180> | `make up` |
| Mailpit | <http://127.0.0.1:8025> | `make up` |
| RabbitMQ management | <http://127.0.0.1:15672> | `make up` |
| Grafana | <http://127.0.0.1:3000> | `make up-obs` |

**`*.localhost` names.** Browsers send every name ending in `.localhost` to your own
machine, so `app.localhost` and `platform.localhost` work without editing your hosts
file. Both reach the gateway on port 8080, which tells the two apps apart by the name
(see [Routes](../gateway/README.md#routes)).

For tools that don't resolve `.localhost`, use `127.0.0.1:8080` and send the name in
the `Host` header, e.g. `curl -H "Host: app.localhost" http://127.0.0.1:8080/api/…`.

## How containers find each other

On a Docker network, each service's name is also its address. `compose.yml` uses these
names in its settings:

| Setting | In | Value |
|---|---|---|
| Database | tenant-admin, keycloak | `postgres:5432` |
| RabbitMQ | tenant-admin | `rabbitmq:5672` |
| Keycloak's keys | gateway, tenant-admin | `http://keycloak:8080/realms/clingrove/protocol/openid-connect/certs` |
| Keycloak admin | keycloak-config, tenant-admin | `http://keycloak:8080` |
| Apps | gateway | `http://tenant-admin:8080`, `http://echo-stub:8080` |
| Email | keycloak (set by keycloak-config) | `mailpit:1025` |
| Logs | alloy, grafana | `http://loki:3100` |

`127.0.0.1` inside a container means *that container*, not your machine. That's why
containers use service names, never `127.0.0.1`.

## One Keycloak, two addresses

Keycloak is reached at two addresses, for two reasons:

| Address | Used by | For |
|---|---|---|
| `http://127.0.0.1:8180` | Your browser and tools | Logging in. Every token says it was issued by `http://127.0.0.1:8180/realms/clingrove`. |
| `http://keycloak:8080` | The gateway and services | Fetching Keycloak's signing keys, and the admin API |

The services check that a token's issuer is exactly `http://127.0.0.1:8180/realms/clingrove`
(`KC_ISSUER_URI`), but fetch the keys over the internal network (`KC_JWK_SET_URI`).
Keycloak allows both because it's set with `KC_HOSTNAME=http://127.0.0.1:8180` and
`KC_HOSTNAME_BACKCHANNEL_DYNAMIC=true`.

Keycloak isn't behind the gateway: it has its own public address.

## The platform address allow-list

The platform app and API (`platform.localhost`) are for Super Users only. On top of the
role check, the gateway accepts them only from the client addresses in
`PLATFORM_ALLOWED_CIDRS`. Everyone else gets 404.

In dev the list is `127.0.0.1/32,::1/128,172.16.0.0/12`. The last range is needed
because Docker Desktop hands requests from your machine to the gateway from its own
network address (`172.x.0.1`), not from `127.0.0.1`. Staging and production will list
real admin networks instead.
