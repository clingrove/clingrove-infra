# Observability: Rules

The rules that keep logs useful, cheap and safe. Part of [Observability](README.md) in
the [clingrove-infra docs](../overview.md).

**Contents**

- [Only four labels](#only-four-labels)
- [Correlation and organisation IDs are metadata](#correlation-and-organisation-ids-are-metadata)
- [Logs are kept 7 days](#logs-are-kept-7-days)
- [No patient data in logs](#no-patient-data-in-logs)

## Only four labels

A **label** is a tag Loki uses to group and find lines quickly, like `service="gateway"`.
Loki stays fast only if labels have few possible values. So there are exactly four:

| Label | Value | Set by |
|---|---|---|
| `service` | The service name, e.g. `tenant-admin`: the compose service, or in Swarm the stack service without `clingrove_` | Alloy, from Docker |
| `container` | The container name, e.g. `clingrove-tenant-admin-1`; in Swarm the task's, e.g. `clingrove_tenant-admin.1.<task id>` | Alloy, from Docker |
| `env` | `dev` in the dev stack; in Swarm `CLINGROVE_ENV` (`local`, `staging` or `production`) | Alloy, for every line |
| `level` | The log level, e.g. `INFO`, `ERROR` | Alloy, from JSON lines only |

The same values come from both stacks, so a query for `{service="gateway"}` works in
either; filter on `env` to tell them apart. How Alloy recognises the containers:
[Overview](README.md#how-containers-are-recognised).

Nothing else may become a label. Loki's automatic `service_name` label is turned off
(`discover_service_name: []` in `config/loki/loki.yaml`), so it doesn't duplicate
`service`.

## Correlation and organisation IDs are metadata

`correlationId` and `orgId` have a new value for almost every request or organisation.
As labels they would slow Loki down, so Alloy stores them as **structured metadata**:
attached to each line, searchable, but not used to group lines.

Query them with a filter after the labels:

```text
{service="tenant-admin"} | correlationId="<id>"
```

Not with `{correlationId="<id>"}`: that finds nothing.

## Logs are kept 7 days

Loki deletes lines older than **7 days** (`retention_period: 168h`, applied by its
compactor). `make reset` deletes them all.

## No patient data in logs

Clingrove is a medical system. **A log line must never contain patient data**: no names,
identifiers such as national ID numbers, clinical values, or free text from records.

The stack helps keep it that way:

- **postgres logs only schema changes** (`log_statement=ddl`), never the values in
  queries. See [Database: Settings](../database/README.md#settings).
- **The gateway doesn't log query strings with personal data.** The E3 test sends a
  national ID in a URL and checks it never appears in the gateway's logs (see
  [Testing](../testing/e3.md)).
- **Labels stay few and generic**, as above, so no personal value ends up as a label.

Services must follow the same rule in their own log lines.
