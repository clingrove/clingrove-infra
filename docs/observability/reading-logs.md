# Observability: Reading logs

Reading logs in Grafana: the dashboard, and the queries you'll use most. Part of
[Observability](README.md) in the [clingrove-infra docs](../overview.md).

**Contents**

- [Open Grafana](#open-grafana)
- [The dashboard](#the-dashboard)
- [Queries](#queries)
- [Without Grafana](#without-grafana)

## Open Grafana

1. `make up-obs`
2. Open <http://127.0.0.1:3000>.
3. Log in as `admin`. The password is in `secrets/grafana_admin`:

   ```text
   type secrets\grafana_admin             # cmd
   Get-Content secrets\grafana_admin      # PowerShell
   cat secrets/grafana_admin              # Git Bash
   ```

## The dashboard

Open **Dashboards → Clingrove → Clingrove · Logs by service**. It has two panels:

| Panel | Shows |
|---|---|
| Log volume by service | How many lines each service wrote over time: spot a burst of errors at a glance |
| Logs | The lines themselves |

Narrow it down with the four boxes at the top:

| Box | Filters by |
|---|---|
| `service` | One or more compose services, e.g. `gateway` |
| `level` | The log level, e.g. `ERROR` (only for services that log JSON) |
| `search` | Text in the line; a regular expression |
| `correlationId` | One request: every line, from every service, that request produced |

**The dashboard is a file.** It comes from `config/grafana/dashboards/logs-by-service.json`,
and so does the Loki data source. Changes you make in Grafana's UI aren't saved. To change
the dashboard, edit the JSON file. Grafana reloads it within 30 seconds.

## Queries

For your own queries, open **Explore** and pick the **Loki** data source. Queries are in
LogQL: first choose lines by **labels** in `{…}`, then filter them.

| To see | Query |
|---|---|
| One service | `{service="gateway"}` |
| All errors of one service | `{service="tenant-admin", level="ERROR"}` |
| Lines containing a word | `{service="keycloak"} \|= "password"` |
| **One request across all services** | `{env="dev"} \| correlationId="<id>"` |
| One organisation's lines | `{service="tenant-admin"} \| orgId="<org UUID>"` |

**Following one request.** The gateway gives every request a correlation ID, and returns
it in the `X-Correlation-Id` response header. Every service that handles the request
logs it. Paste it into the `correlationId` box, or use the query above, to see the
gateway's line and the service's lines of that one request together.

`correlationId` and `orgId` aren't labels, so they go after `|`, not inside `{…}`. See
[Rules](rules.md).

## Without Grafana

`make logs` works without the observability profile:

| You type | Shows |
|---|---|
| `make logs` | Every service, live (Ctrl+C to stop) |
| `make logs s=keycloak` | One service |
| `make logs-apps` | The apps only: gateway, echo-stub, tenant-admin |

These show only what the containers still hold. Grafana keeps 7 days, across restarts.
