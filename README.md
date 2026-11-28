# clingrove-infra

Local Docker Compose dev stack for Clingrove, a multi-tenant EMR. One Compose file
(`compose.yml`, project name `clingrove`) with two networks: `edge` and `internal`.

## Prerequisites

- Docker with Compose v2 (`docker compose`)
- make
- openssl (optional; the secrets script falls back to `/dev/urandom`)
- yamllint and gitleaks (only for `make ci`; gitleaks is optional)

## Quick start

```sh
make init     # create missing secrets listed in secrets.manifest
make config   # validate compose.yml
make help     # list targets
```

## Secrets

- Secret names are listed in `secrets.manifest`, one per line (`[a-z0-9_]+`, `#` comments allowed).
- `make init` writes a 32-char random value to `secrets/<name>` for each missing name and keeps existing files.
- `secrets/` is gitignored. Never commit secrets, and never put secret values in `compose.yml`,
  `.env` files or scripts.
- Host ports bind to `127.0.0.1` only. Images use exact pinned tags, never `latest`.

## CI

GitHub Actions (`.github/workflows/ci.yml`) runs on every pull request and on pushes to `main`:

| Check      | What it does                                                                   |
|------------|--------------------------------------------------------------------------------|
| `compose`  | `make init` (generates throwaway secrets), then `docker compose config -q`     |
| `lint`     | `yamllint` (config in `.yamllint`) on `compose.yml`, `.github/` and `config/`  |
| `secrets`  | gitleaks CLI (pinned, checksum-verified) on the full git history; config in `.gitleaks.toml` |

Mark all three (`compose`, `lint`, `secrets`) as required status checks in the branch
protection rule for `main`.

Reproduce locally with `make ci` (needs `yamllint`; the gitleaks scan is skipped with a
message if `gitleaks` is not installed).

## Services

| Service    | Host port        | Credentials                                          |
|------------|------------------|------------------------------------------------------|
| `postgres` | `127.0.0.1:5432` | user `postgres`, password in `secrets/postgres_password` |

PostgreSQL 18 (`postgres:18.7`), data in the named volume `clingrove_pgdata` (mounted at
`/var/lib/postgresql`). One database per service is created by later tasks.

```sh
make up     # docker compose up -d --wait
make psql   # psql as postgres
make ps     # status
make down   # stop (data is kept)
```

## PostgreSQL settings

Set as `-c` flags in the `command` of service `postgres` in `compose.yml` (the image's
default `postgresql.conf` is not replaced).

| Setting               | Value             | Why                                                        |
|-----------------------|-------------------|------------------------------------------------------------|
| `max_connections`     | `200`             | 9 services x pool 10 + Keycloak + headroom                 |
| `timezone`            | `UTC`             | Sessions and `timestamptz` output in UTC                   |
| `log_timezone`        | `UTC`             | Log timestamps in UTC                                      |
| `password_encryption` | `scram-sha-256`   | New role passwords hashed with SCRAM, never MD5            |
| `log_statement`       | `ddl`             | Log schema changes only, never statements carrying data    |
| `log_connections`     | `on`              | Audit who connects                                         |
| `log_disconnections`  | `on`              | Audit session end and duration                             |
| `log_line_prefix`     | `%m [%p] db=%d user=%u app=%a ` | Timestamp, PID, database, user, application  |

**Rule:** `log_statement` must stay `ddl`. Never set it to `mod` or `all`, and do not enable
`log_min_duration_statement` or similar statement logging: data values (PHI) must never
reach the logs.
