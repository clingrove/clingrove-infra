# Scripts

Every script in the repo: what it does, what it reads and writes, and what runs it. You
rarely run a script yourself: a `make` shortcut or a container runs it for you. Part of
the [clingrove-infra docs](../overview.md).

## Pages in this folder

| Page | What's in it |
|---|---|
| [Overview](README.md) (this page) | All scripts in one table, and the rules they follow |
| [Setup scripts](setup.md) | `doctor.sh`, `init-secrets.sh`, `render-rabbitmq-definitions.sh` |
| [Container wrappers](wrappers.md) | The scripts that start Keycloak, keycloak-config and the database setup inside their containers |

## On this page

- [All scripts](#all-scripts)
- [Where they run](#where-they-run)
- [Rules every script follows](#rules-every-script-follows)

## All scripts

| Script | Run by | What it does | Details |
|---|---|---|---|
| `scripts/doctor.sh` | `make doctor` | Checks your tools and free ports. Changes nothing. | [Setup scripts](setup.md#doctorsh) |
| `scripts/init-secrets.sh` | `make init` | Creates missing secret files in `secrets/` | [Setup scripts](setup.md#init-secretssh) |
| `scripts/render-rabbitmq-definitions.sh` | `make rabbit-definitions` (before every `up*`) | Writes RabbitMQ's users file | [Setup scripts](setup.md#render-rabbitmq-definitionssh) |
| `db/initdb/10-bootstrap.sh` | postgres, on its first start | Runs `db/bootstrap.sh` | [Container wrappers](wrappers.md#dbinitdb10-bootstrapsh) |
| `db/bootstrap.sh` | `10-bootstrap.sh`, or `make db-bootstrap` | Creates the databases and their logins | [Database: setup](../database/setup.md) |
| `config/keycloak/entrypoint.sh` | The keycloak container, at start | Reads Keycloak's passwords, then starts Keycloak | [Container wrappers](wrappers.md#configkeycloakentrypointsh) |
| `config/keycloak-config/entrypoint.sh` | The keycloak-config container (`make kc-apply`) | Reads its secrets, picks the realm files, then loads them | [Container wrappers](wrappers.md#configkeycloak-configentrypointsh) |
| `scripts/test-e3.sh` | `make test-e3` | The 15-check end-to-end test | [Testing: E3](../testing/e3.md) |
| `tests/*.sh` | `make test-*` | The stack tests | [Testing](../testing/README.md) |

## Where they run

```text
your machine                         inside a container
──────────────────────────           ───────────────────────────────────────────
scripts/doctor.sh                    db/initdb/10-bootstrap.sh   (postgres)
scripts/init-secrets.sh              db/bootstrap.sh             (postgres)
scripts/render-rabbitmq-…sh          config/keycloak/entrypoint.sh         (keycloak)
scripts/test-e3.sh, tests/*.sh       config/keycloak-config/entrypoint.sh  (keycloak-config)
```

Scripts on your machine run in **bash**, which `make` starts for you. On Windows, run
`make` in **Git Bash**: from cmd or PowerShell, `bash` is usually
`C:\Windows\System32\bash.exe`, the WSL launcher, and the scripts fail (see
[Which terminal on Windows](../running/ide.md#which-terminal-on-windows)).

Scripts inside a container are **mounted read-only** from this repo, so editing one here
takes effect at the container's next start.

## Rules every script follows

- **Never print a secret.** Scripts read passwords from files, and print only names.
- **Never put a secret on a command line**, where other programs could see it. Passwords
  go through standard input, a file only you can read, or an environment variable of one
  process.
- **Stop at the first error** (`set -euo pipefail` or `set -eu`), with a message saying
  what to do.
- **Safe to run again.** Each one checks what exists before creating it.
