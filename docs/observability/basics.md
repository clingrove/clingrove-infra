# Observability: Basics

What logs are, how they travel from a container to your screen, and every word you'll
meet in Loki, Alloy and Grafana, from zero. Read this first if the rest of
[Observability](README.md) is confusing. Part of the [clingrove-infra docs](../overview.md).

**Contents**

- [1. Why observability](#1-why-observability)
- [2. A log line](#2-a-log-line)
- [3. Plain and structured logs](#3-plain-and-structured-logs)
- [4. Log levels](#4-log-levels)
- [5. Where a container's logs go](#5-where-a-containers-logs-go)
- [6. The three tools, on one picture](#6-the-three-tools-on-one-picture)
- [7. Alloy: the collector](#7-alloy-the-collector)
- [8. Loki: the store](#8-loki-the-store)
- [9. Labels and streams](#9-labels-and-streams)
- [10. Structured metadata](#10-structured-metadata)
- [11. Grafana: the screen](#11-grafana-the-screen)
- [12. LogQL: asking Loki](#12-logql-asking-loki)
- [13. Correlation ID: one request across services](#13-correlation-id-one-request-across-services)
- [14. Retention](#14-retention)
- [15. Provisioning: Grafana set up from files](#15-provisioning-grafana-set-up-from-files)
- [16. See it yourself](#16-see-it-yourself)

## 1. Why observability

When something goes wrong, you need to see what happened inside the stack. With ten
containers, opening each one's logs separately doesn't work. **Observability** means
being able to see inside a running system. It has three usual parts:

| Part | Answers | In this stack |
|---|---|---|
| **Logs** | *What happened?* Lines of text, one per event | **Yes**: Alloy, Loki, Grafana |
| **Metrics** | *How much, how fast?* Numbers over time, e.g. requests per second | Not yet |
| **Traces** | *Where did the time go?* One request's path through services, with timings | Not yet; the correlation ID covers part of it |

These docs are only about **logs**.

## 2. A log line

A program writes a **log line** each time something worth noting happens:

```text
2026-12-05T10:15:02.114Z  INFO  Organisation updated
```

Usually: **when**, **how serious** (the level), and **what**.

## 3. Plain and structured logs

| Kind | Looks like | Written by |
|---|---|---|
| **Plain** | `2026-12-05 10:15:02 LOG: database system is ready` | postgres, RabbitMQ, Keycloak |
| **Structured** (JSON) | `{"level":"INFO","message":"Organisation updated","correlationId":"…","orgId":"…"}` | The Clingrove services: gateway, tenant-admin, … |

A structured line has **named fields**, so a tool can pick out the level or the
correlation ID without guessing. Alloy reads the fields from JSON lines and leaves plain
lines as they are.

## 4. Log levels

| Level | Means | Example |
|---|---|---|
| `ERROR` | Something failed | A database query failed |
| `WARN` | Something odd, but it carried on | A retry was needed |
| `INFO` | Normal, noteworthy event | A service started, an organisation was updated |
| `DEBUG` | Detail for developers | Usually off |

Filtering by level is the quickest way to find trouble: start with `ERROR`.

## 5. Where a container's logs go

A container program doesn't write log files. It writes to its **output**: **stdout**
(normal output) and **stderr** (error output), like a program printing in a terminal.

**Docker keeps that output** for each container. That's what `make logs` and `docker
compose logs` show. But Docker's copy is per container and gone when the container is
deleted. Hence a central store.

## 6. The three tools, on one picture

```mermaid
flowchart LR
  subgraph C["containers"]
    c1["gateway<br/>(JSON)"]
    c2["tenant-admin<br/>(JSON)"]
    c3["postgres<br/>(plain)"]
  end
  D[["Docker<br/>keeps each container's output"]]
  A["Alloy<br/>collect · label · parse"]
  L[("Loki<br/>store · index by labels")]
  G["Grafana :3000<br/>dashboard · Explore"]
  Y(["You"])

  C -->|"1 · stdout / stderr"| D
  D -->|"2 · read via the Docker socket"| A
  A -->|"3 · push, with labels"| L
  G -->|"4 · LogQL query"| L
  Y -->|"5 · look"| G
```

1. **Containers write** their lines to stdout and stderr. Docker keeps them.
2. **Alloy reads** every `clingrove` container's lines from Docker.
3. **Alloy pushes** them to Loki, with labels attached and JSON fields picked out.
4. **Grafana asks Loki** with a query.
5. **You look** at the result in Grafana.

Like a library: Alloy is the courier collecting books, Loki is the shelves with a
catalogue, Grafana is the reading room.

## 7. Alloy: the collector

**Alloy** is a **collector** (also called an *agent*): a program whose only job is to
gather logs and send them on.

| Word | Meaning here |
|---|---|
| **Docker socket** | `/var/run/docker.sock`, the door to Docker itself. Alloy uses it, read-only, to list containers and read their output. Anyone with it controls Docker, so only Alloy may have it. |
| **Discovery** | Alloy asks Docker which containers exist, again and again, so a new container is picked up by itself |
| **Relabel** | Rules turning Docker's details into labels: keep only project `clingrove`, drop Alloy itself, name `service` and `container` |
| **Pipeline / stages** | Steps each line goes through: read JSON fields, set the `level` label, attach `correlationId` and `orgId` |
| **Position** | Where Alloy stopped reading each container, kept in volume `clingrove_alloy`, so a restart doesn't send lines twice |

Its settings: `config/alloy/config.alloy`. Its debug page, showing the pipeline:
<http://127.0.0.1:12345>.

## 8. Loki: the store

**Loki** stores log lines and finds them again. It's different from a search engine: it
**doesn't index the text** of lines, only their labels. That keeps it small and cheap.

| Word | Meaning |
|---|---|
| **Chunk** | A compressed block of lines from one stream, saved on disk |
| **Index** | The catalogue: which labels have lines in which chunks, over which time |
| **Schema** | How chunks and index are laid out on disk (`tsdb`, `v13`). Set once; you won't touch it. |
| **Compactor** | Background job tidying the index and deleting old lines (retention) |
| **Push** | How lines arrive: Alloy sends them to `http://loki:3100/loki/api/v1/push` |

To find lines, Loki first uses the index to pick chunks by **labels**, then reads those
chunks and filters the text. So **choosing labels well is everything**.

## 9. Labels and streams

A **label** is a tag on every line, `name="value"`. This stack has exactly four:

| Label | Example |
|---|---|
| `service` | `gateway` |
| `container` | `clingrove-gateway-1` |
| `env` | `dev` |
| `level` | `ERROR` (JSON lines only) |

A **stream** is all the lines with **the same set of label values**, e.g. every line
with `service="gateway", container="clingrove-gateway-1", env="dev", level="INFO"`. Loki
stores and finds lines stream by stream.

**Cardinality** is how many different values a label can take. `level` has 4: low.
A correlation ID has a new value for every request: very high. Each new value makes a
new stream, and millions of tiny streams make Loki slow and huge. That's the rule:
**only low-cardinality labels**. More: [Rules](rules.md#only-four-labels).

## 10. Structured metadata

What about values you need to search by but that change all the time, like the
correlation ID? Loki has a third place, between label and text:

| Where | Example | Groups lines | Searchable | Cost |
|---|---|---|---|---|
| **Label** | `service`, `level` | Yes, makes streams | Fast | Expensive per value |
| **Structured metadata** | `correlationId`, `orgId` | No | Yes, with a filter | Cheap |
| **Text of the line** | `Organisation updated` | No | Yes, by scanning | Cheap |

Alloy attaches `correlationId` and `orgId` as **structured metadata**: stored with each
line, searchable, but not making streams.

## 11. Grafana: the screen

**Grafana** shows data from other systems. It stores no logs itself.

| Word | Meaning here |
|---|---|
| **Data source** | A connection to a system Grafana reads: one, `Loki`, at `http://loki:3100` |
| **Dashboard** | A saved page of panels: **Clingrove · Logs by service** |
| **Panel** | One box on a dashboard: a chart or a list of lines |
| **Variable** | A box at the top of a dashboard that changes every panel's query: `service`, `level`, `search`, `correlationId` |
| **Time range** | Top right: which period you're looking at. The dashboard opens on the last hour. Lines outside the range don't show. |
| **Explore** | A page for typing your own queries, without a dashboard |
| **Folder** | Dashboards are grouped: ours is in `Clingrove` |

Log in at <http://127.0.0.1:3000> as `admin`.

## 12. LogQL: asking Loki

Loki's query language is **LogQL**. A query has two parts: first **which streams**, then
**which lines**.

```text
{service="gateway", level="ERROR"}  |= "timeout"  | correlationId="…"
└── 1. stream selector ───────────┘ └ 2. line filter ┘ └ 3. metadata filter ┘
```

1. **Stream selector**, in `{…}`, labels only. Required. Picks streams through the index.
2. **Line filter**: keep lines whose text contains (`|=`), doesn't contain (`!=`) or
   matches a regular expression (`|~`).
3. **Metadata or label filter**, after `|`: keep lines whose field has a value.

| Operator | Means |
|---|---|
| `=` / `!=` | Equals / doesn't equal |
| `=~` / `!~` | Matches / doesn't match a regular expression, e.g. `service=~"gateway\|tenant-admin"` |
| `\|=` / `!=` | Line contains / doesn't contain text |
| `\|~` | Line matches a regular expression |

**Counting instead of listing.** Wrap a query to get numbers over time:

```text
sum by (service) (count_over_time({env="dev"} [5m]))
```

*For each service, how many lines in each 5-minute window.* The dashboard's **Log
volume by service** chart is this kind of query.

## 13. Correlation ID: one request across services

One click in the app can pass through the gateway, tenant-admin and Keycloak. Each
writes its own lines. To find the lines of **that one request**, they all share an ID:

```mermaid
sequenceDiagram
  autonumber
  participant B as Browser
  participant GW as gateway
  participant TA as tenant-admin
  participant L as Loki

  B->>GW: request (no X-Correlation-Id)
  GW->>GW: make ID 7f3c…, log a line with it
  GW->>TA: forward, with X-Correlation-Id: 7f3c…
  TA->>TA: log lines with correlationId 7f3c…
  TA-->>GW: response
  GW-->>B: response, with X-Correlation-Id: 7f3c…
  Note over L: Alloy has sent all those lines here
  B->>L: (you, in Grafana) correlationId = 7f3c…
```

1. **A request arrives** at the gateway.
2. **The gateway gives it an ID**, a new UUID, unless the caller sent a valid one. Junk
   values are replaced.
3. **It forwards the ID** to the service, in the `X-Correlation-Id` header.
4. **The service logs** with the same ID, as `correlationId` in its JSON lines.
5. **The service answers.**
6. **The gateway returns the ID** to the caller in the response header.
7. **You search by it** in Grafana and see every line of that one request, from every
   service, in order.

## 14. Retention

**Retention** is how long logs are kept: **7 days** here. The compactor deletes older
lines. `make reset` deletes them all. Logs are only collected while Alloy runs, so
anything from before `make up-obs` isn't there.

## 15. Provisioning: Grafana set up from files

**Provisioning** means Grafana creates its data source and dashboards from files at
start, instead of someone clicking them together:

| File | Creates |
|---|---|
| `config/grafana/provisioning/datasources/loki.yaml` | The `Loki` data source |
| `config/grafana/provisioning/dashboards/clingrove.yaml` | Tells Grafana to load dashboards from `config/grafana/dashboards/` |
| `config/grafana/dashboards/logs-by-service.json` | The dashboard itself |

Edits made in Grafana's page can't be saved over a provisioned dashboard. To change it,
edit the JSON file; Grafana reloads it within 30 seconds. A quick way: change it in the
page, use **Export → JSON**, and paste the result into the file.

## 16. See it yourself

1. `make up-obs`, and use the app or run `make test-e3` so there are some lines.
2. Open <http://127.0.0.1:3000>, log in as `admin` (password in `secrets/grafana_admin`).
3. **Dashboards → Clingrove → Clingrove · Logs by service.** Pick a service in the
   `service` box.
4. **Explore**, data source **Loki**, switch to **Code**, and try:

   ```text
   {service="gateway"}
   {env="dev", level="ERROR"}
   {service="keycloak"} |= "login"
   sum by (service) (count_over_time({env="dev"} [5m]))
   ```

5. Copy a correlation ID from a gateway line, then:
   `{env="dev"} | correlationId="<that ID>"`.

How Loki, Alloy and Grafana are set up in this stack: [Overview](README.md). The queries
you'll use most: [Reading logs](reading-logs.md).
