# Networking: Docker basics

What a container and a network are, and how containers talk to each other, from zero,
with this stack's own containers as examples. Read this first if the rest of
[Networking](README.md) is confusing. Part of the [clingrove-infra docs](../overview.md).

**Contents**

- [1. A container is a small separate computer](#1-a-container-is-a-small-separate-computer)
- [2. A network is a switch](#2-a-network-is-a-switch)
- [3. Containers call each other by name](#3-containers-call-each-other-by-name)
- [4. Same network, or no talking](#4-same-network-or-no-talking)
- [5. A container on two networks](#5-a-container-on-two-networks)
- [6. Your machine is outside: published ports](#6-your-machine-is-outside-published-ports)
- [7. One request, start to end](#7-one-request-start-to-end)
- [8. See it yourself](#8-see-it-yourself)

## 1. A container is a small separate computer

Treat each container as its own small computer:

- It runs one program: postgres runs PostgreSQL, gateway runs the gateway.
- It has its **own IP address**, e.g. postgres is `172.26.0.6`.
- It has its **own `127.0.0.1`**. Inside a container, `127.0.0.1` (localhost) means
  *that container itself*, not your machine and not another container.

So when the gateway wants the database, it can't use `127.0.0.1:5432`: that would look
for PostgreSQL inside the gateway container, where there is none.

## 2. A network is a switch

A small computer on its own can't talk to anything. It needs a cable into a **switch**.
A Docker network is that switch: a private network Docker creates on your machine.

```text
          network: internal  (the switch)
   ┌──────────┬──────────┬──────────┬──────────┐
   │          │          │          │          │
postgres   rabbitmq   keycloak   gateway   tenant-admin …
172.26.0.6 172.26.0.4 172.26.0.7 172.26.0.8 172.26.0.5
```

When a container is plugged into a network, Docker gives it an IP address **on that
network**. Every container on `internal` has an address `172.26.0.x`.

`compose.yml` creates two switches, `edge` and `internal`, and says which container is
plugged into which:

```yaml
networks:
  edge: {}
  internal: {}

services:
  postgres:
    networks:
      - internal        # one cable
  gateway:
    networks:
      - edge            # two cables
      - internal
```

## 3. Containers call each other by name

IP addresses change every time containers are recreated, so nobody types them. Instead,
each network has a built-in **name lookup** (DNS), run by Docker. Each container is
known by its service name.

```text
tenant-admin: "where is postgres?"
Docker DNS:   "postgres is 172.26.0.6"
tenant-admin: connects to 172.26.0.6, port 5432
```

That's why `compose.yml` and the settings say `postgres:5432`, `rabbitmq:5672`,
`http://keycloak:8080`: a **service name and a port**. The full list is in
[How containers find each other](README.md#how-containers-find-each-other).

## 4. Same network, or no talking

The name lookup only knows the containers **on the same network** as the one asking.

| Asked from | `postgres` | Why |
|---|---|---|
| A container on `internal` | Found: `172.26.0.6` | postgres is on `internal` |
| A container on `edge` only | `Could not resolve host: postgres` | postgres isn't on `edge` |

Both results are real, from the [commands below](#8-see-it-yourself). **The rule: two
containers can talk only if they share at least one network.**

## 5. A container on two networks

A container can have cables into two switches. It then has **two IP addresses**, one on
each network. In this stack, gateway and keycloak do:

| Container | On `edge` | On `internal` |
|---|---|---|
| keycloak | `172.27.0.2` | `172.26.0.7` |
| gateway | `172.27.0.3` | `172.26.0.8` |
| postgres | none | `172.26.0.6` |

```text
                 edge                              internal
           ┌──────────────┐                ┌──────────────────────┐
           │              │                │                      │
           │      ●───────┼─── gateway ────┼───────●              │
           │              │                │         tenant-admin │
           │      ●───────┼─── keycloak ───┼───────●  echo-stub   │
           │              │                │         postgres     │
           └──────────────┘                │         rabbitmq …   │
                                           └──────────────────────┘
```

The two networks stay separate: being plugged into both doesn't join them. The gateway
can talk to both sides, but a container on `edge` alone still can't reach postgres.

Why these two need both: [The two networks](README.md#the-two-networks).

## 6. Your machine is outside: published ports

Your own machine (Windows, your browser, psql) is **not plugged into these networks**.
You can't open `172.26.0.6` from your browser.

To let you in, `compose.yml` **publishes** some ports. A published port is a door from
your machine into one container:

```yaml
  keycloak:
    ports:
      - "127.0.0.1:8180:8080"
    #    └── your machine ─┘ └ inside the container
```

Read it as: *"`127.0.0.1:8180` on my machine leads to port `8080` inside the keycloak
container."* The two numbers can differ: Keycloak listens on 8080 inside, but 8080 on
your machine is already the gateway's, so it's 8180 outside.

So there are two ways to reach the same container:

| From | Address for Keycloak | Goes through |
|---|---|---|
| Your machine | `http://127.0.0.1:8180` | The published port (the door) |
| Another container | `http://keycloak:8080` | The network (the switch) |

A container with **no published port**, like tenant-admin or echo-stub, can't be reached
from your machine at all, only from other containers on its network. The table of
published ports: [Ports on your machine](README.md#ports-on-your-machine).

## 7. One request, start to end

A browser asks the clinic app for something that needs the database:

```mermaid
sequenceDiagram
  autonumber
  participant B as Browser (your machine)
  participant GW as gateway
  participant DNS as Docker DNS
  participant TA as tenant-admin
  participant PG as postgres

  B->>GW: http://app.localhost:8080/api/v1/admin/…
  GW->>DNS: where is tenant-admin?
  DNS-->>GW: 172.26.0.5
  GW->>TA: forward the request (port 8080)
  TA->>DNS: where is postgres?
  DNS-->>TA: 172.26.0.6
  TA->>PG: query (port 5432)
  PG-->>TA: rows
  TA-->>GW: response
  GW-->>B: response
```

1. **Browser → gateway.** The browser is on your machine, outside the networks. It comes
   in through the gateway's published port, `127.0.0.1:8080`.
2. **Gateway asks for tenant-admin.** Its route says `http://tenant-admin:8080`. It asks
   Docker's name lookup on `internal`, the network they share.
3. **The answer:** tenant-admin is `172.26.0.5`.
4. **Gateway → tenant-admin**, over `internal`. tenant-admin has no published port, so
   this is the only way in.
5. **tenant-admin asks for postgres.** Its database setting says `postgres:5432`.
6. **The answer:** postgres is `172.26.0.6`.
7. **tenant-admin → postgres**, over `internal`.
8. **postgres answers** with the rows.
9. **tenant-admin answers** the gateway.
10. **The gateway answers** the browser, back through the published port.

Only step 1 and step 10 cross from your machine into the stack. Everything else happens
on `internal`, by name.

## 8. See it yourself

These work in cmd, PowerShell and Git Bash, while the stack runs.

**The networks:**

```text
docker network ls --filter name=clingrove
```

**Who's plugged into a network, and their addresses:**

```text
docker network inspect clingrove_internal --format "{{range .Containers}}{{.Name}}  {{.IPv4Address}}{{println}}{{end}}"
docker network inspect clingrove_edge --format "{{range .Containers}}{{.Name}}  {{.IPv4Address}}{{println}}{{end}}"
```

The second one lists only gateway and keycloak.

**Ask the name lookup, from each network.** Each command starts a tiny throwaway
container plugged into one network, asks for `postgres`, and deletes itself:

```text
docker run --rm --network clingrove_internal alpine:3.22 nslookup postgres
docker run --rm --network clingrove_edge curlimages/curl:8.17.0 -sS http://postgres:5432
```

- The first answers `Address: 172.26.0.6`: found.
- The second fails with `Could not resolve host: postgres`: from `edge`, postgres doesn't
  exist.

Your addresses may differ from the ones on this page: Docker picks them when it creates
the networks.
