# Observability

How every container's logs are collected, stored and read. Part of the
[clingrove-infra docs](../overview.md).

New to logs and Grafana? Read [Basics](basics.md) first.

## Pages in this folder

| Page | What's in it |
|---|---|
| [Basics](basics.md) | From zero: log lines and levels, collector, labels and streams, structured metadata, LogQL, correlation ID |
| [Overview](README.md) (this page) | The log pipeline, its three containers, starting it |
| [Reading logs](reading-logs.md) | Grafana, the dashboard, and queries, e.g. one request by its correlation ID |
| [Rules](rules.md) | Labels, structured metadata, how long logs are kept, and no patient data |

## On this page

- [The log pipeline](#the-log-pipeline)
- [The three containers](#the-three-containers)
- [Starting and stopping](#starting-and-stopping)
- [In the Swarm stack](#in-the-swarm-stack)

## The log pipeline

Every container writes its log lines to its output. **Alloy** reads them, **Loki**
stores them, and you read them in **Grafana**.

```mermaid
flowchart LR
  subgraph containers["every container of project clingrove"]
    c1["postgres"]
    c2["keycloak"]
    c3["gateway"]
    c4["tenant-admin"]
    c5["…"]
  end
  alloy["alloy<br/>reads, labels, parses"]
  loki[("loki<br/>stores 7 days")]
  grafana["grafana :3000<br/>search and dashboard"]
  you(["You"])

  containers -.->|"log lines, via the Docker socket"| alloy
  alloy -->|push| loki
  grafana -->|query| loki
  you --> grafana
```

1. **Alloy** asks Docker for the containers of project `clingrove` (all but itself) and
   reads their log lines. See [How containers are recognised](#how-containers-are-recognised).
2. It adds **labels**: which service, which container, `env=dev`, and the log level.
3. Lines in JSON, the services' structured logs, are **parsed**: their level, correlation
   ID and organisation ID are picked out. Other lines, from postgres, RabbitMQ or
   Keycloak, pass through unchanged.
4. Alloy **pushes** them to Loki.
5. **Grafana** queries Loki and shows the lines.

A new service needs nothing extra: Alloy picks up every container of the project, named
by its compose service.

### How containers are recognised

The same `config/alloy/config.alloy` serves the dev stack (`compose.yml`) and the Swarm
stack (`stack/stack.yml`). Alloy reads Docker's own labels on each container:

| | Dev stack (compose) | Swarm stack |
|---|---|---|
| Kept when | `com.docker.compose.project` is `clingrove` | `com.docker.stack.namespace` is `clingrove` |
| `service` label | `com.docker.compose.service`, e.g. `gateway` | `com.docker.swarm.service.name` without `clingrove_`: `clingrove_gateway` → `gateway` |
| `container` label | Container name, e.g. `clingrove-gateway-1` | Task's container name, e.g. `clingrove_gateway.1.<task id>` (new on every restart or update) |
| `env` label | `dev` (`CLINGROVE_ENV` is not set) | `CLINGROVE_ENV` of the stack: `local`, `staging` or `production` |

Containers of any other project or stack are never read. Alloy's own logs are dropped in
both stacks (by its `service` label, `alloy`). So the same queries and the dashboard work
in both; only `env` and `container` differ.

## The three containers

| | Loki | Alloy | Grafana |
|---|---|---|---|
| Image | `grafana/loki:3.7.11` | `grafana/alloy:v1.22.0` | `grafana/grafana:13.3.2` |
| Job | Stores logs | Collects logs | Shows logs |
| Port on your machine | none (inside: `loki:3100`) | 12345, a debug page | 3000 |
| Data kept in | volume `clingrove_loki` | volume `clingrove_alloy` (its reading position) | volume `clingrove_grafana` |
| Settings | `config/loki/loki.yaml` | `config/alloy/config.alloy` | `config/grafana/` |
| Waits for | nothing | loki | loki |
| Health check | none: the image has no shell or curl, see `make loki-ready` | none | `/api/health` |

**Alloy and the Docker socket.** Alloy mounts `/var/run/docker.sock`, read-only, to find
containers and read their logs. Access to that socket gives full control of Docker on
your machine, so **no other service may mount it**.

**Loki** runs as one process, storing on its volume. It has no login (`auth_enabled:
false`): it's reachable only from inside the stack.

**Grafana's** login is `admin`, with the password in `secrets/grafana_admin`. Anonymous
access and sign-up are off.

## Starting and stopping

The three containers are in the `observability` profile, so `make up` doesn't start
them.

| You type | What happens |
|---|---|
| `make up-obs` | Starts the core stack plus Loki, Alloy and Grafana, and loads the realm |
| `make loki-ready` | Waits until Loki answers. Loki has no health check, so this asks it from a temporary container on the `internal` network. |
| `make down` | Stops everything, logs kept |
| `make reset` | Stops everything and deletes the logs too |

Logs are collected only while Alloy runs. Start with `make up-obs` before the thing you
want to look at, not after.

## In the Swarm stack

`stack/stack.yml` runs the same three images (CLG-252), on the `internal` network only,
with no published port. Differences from the dev stack:

- **Alloy runs on every node** (`mode: global`): each task reads the containers of its own
  node through that node's Docker socket, read-only. Its UI listens on loopback inside the
  container only.
- **Settings are Swarm configs** made from the same files in `config/`, so they are LF only
  (`.gitattributes`); a change gets a new config name and rolls the service.
- **Volumes have their own names**: `clingrove_stack_loki`, `clingrove_stack_alloy`,
  `clingrove_stack_grafana`.
- **Grafana's admin password** comes from the Docker secret `grafana_admin`, read only on the
  first start (empty volume). Grafana has no address yet.

Details and open decisions (Loki storage, retention, a Docker socket proxy): [Production
stack](../production/stack.md).
