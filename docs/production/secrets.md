# Secrets on a server (Docker Swarm)

`scripts/stack/create-secrets.sh` (CLG-254) creates the Docker secrets of the stack
(`stack/stack.yml`) on a staging or production Swarm, with **new** values. It saves an
encrypted copy of every value first, then creates the secrets. `compose.yml` and the dev
secrets in `secrets/` are not used and not changed.

How the dev stack gets its secrets: [Secrets](../secrets/README.md). The stack itself:
[Production stack](stack.md).

## Secrets

Every name of `secrets.manifest` except the ones marked `:dev`, plus `rabbitmq_definitions`.
Formats: **password** = 32 random letters and digits; **key32** = 32 random bytes, base64
(44 characters). No value ends in a newline.

| Secret | Format | Purpose |
|---|---|---|
| `postgres_password` | password | Postgres superuser. |
| `db_<svc>_owner`, `db_<svc>_app`, `db_<svc>_platform` | password | Database roles of every key in `db/services.txt` (tenant_admin, patient, scheduling, clinical, billing, document, notification, audit, reporting; 27 secrets). Postgres creates all roles at its first start; the owner role runs Flyway. |
| `db_tenant_admin_registry` | password | Registry login of tenant-admin (`db/extra-roles.txt`). |
| `db_keycloak` | password | Keycloak's database login. |
| `mq_admin` | password | RabbitMQ administrator `clingrove_admin`. |
| `mq_<svc>` | password | RabbitMQ user `<svc>_svc` of every key in `db/services.txt` (9 secrets). |
| `rabbitmq_definitions` | JSON | RabbitMQ users (password hashes of all `mq_*`), vhost and permissions, rendered by `scripts/render-rabbitmq-definitions.sh` from the new `mq_*` values. |
| `kc_admin` | password | Keycloak bootstrap admin `kcadmin`. |
| `kc_tenant_admin_client_secret` | password | Keycloak client secret of tenant-admin. |
| `kc_patient_client_secret` | password | Keycloak client secret of patient-service. |
| `tenant_admin_field_key`, `tenant_admin_blind_key` | key32 | tenant-admin field encryption and blind-index keys. |
| `patient_field_key`, `patient_blind_key` | key32 | patient-service field encryption and blind-index keys. |
| `patient_intake_key`, `patient_intake_session_key`, `patient_captcha_key` | key32 | patient-service intake link, intake session and captcha keys. |
| `grafana_admin` | password | Grafana login `admin`. Read only at Grafana's first start (empty volume). |

Never on a server: `kc_dev_user_password` (`:dev`, password of the dev seed users).

### Created before any service uses them

No service mounts these yet. They are created now because `rabbitmq_definitions` holds
the password hash of every `mq_*` user: it can only be rendered when all `mq_*` values are
known, and Swarm never shows a value again. Creating them later would mean rebuilding
`rabbitmq_definitions` and changing every RabbitMQ password (see [Stop cases](#stop-cases)).

| Secret | Why it exists |
|---|---|
| `mq_admin` | RabbitMQ administrator login, kept for operators. Only its hash is used, in `rabbitmq_definitions`. |
| `mq_scheduling`, `mq_clinical`, `mq_billing`, `mq_document`, `mq_notification`, `mq_audit`, `mq_reporting` | RabbitMQ users of services not in the stack yet. Their users are already in `rabbitmq_definitions`; the services mount them when they are added. |

The `db_*` roles of those services are used already: postgres creates them at its first start.

## The age key pair

The encrypted copy is encrypted with [age](https://age-encryption.org) to one public key.
Only the matching private key opens it. Make one key pair per environment, on your laptop:

```bash
# Windows: winget install FiloSottile.age, then reopen the terminal. Linux/macOS: package age.
umask 077
age-keygen -o clingrove-staging.agekey      # private key: never in this repo, never on the server
age-keygen -y clingrove-staging.agekey      # prints the public key (age1...): give it to --recipient
```

age 1.4 makes a post-quantum key by default (`age1pq1...`, long); an older `age1...` key
works too. The public key is not a secret.

## Running the script

On your laptop, with a Docker context that points to a **manager** of the target Swarm (or on
the manager itself), and age, openssl, tar and docker installed:

```bash
docker context use clingrove-staging        # the target Swarm; the script shows it before it asks
scripts/stack/create-secrets.sh staging \
  --recipient age1... \
  --out /path/outside/the/repo \
  --dry-run                                 # checks and names only; run again without it
```

1. It checks, and creates nothing if a check fails: every secret of `stack/stack.yml` is a
   manifest name (not `:dev`) or `rabbitmq_definitions`; the recipient is an age public key;
   `--out` exists and is outside this repo; the tools are installed; Docker answers and is a
   Swarm manager.
2. It looks at the existing secrets (see [Stop cases](#stop-cases)).
3. It shows the Docker context, the server name, the environment and the names to create,
   and goes on only after you type the environment name (`staging`).
4. It generates the values in a private temporary folder (`/dev/shm` when usable, otherwise
   `$TMPDIR`; removed on every exit, Ctrl+C included), renders `rabbitmq_definitions`, and
   writes `<out>/clingrove-secrets-<env>-<UTC time>.age`: a tar of every new value, one file
   per secret named exactly like it, encrypted to the recipient. It never overwrites a file.
5. It runs `docker secret create --label clingrove.env=<env> <name> -` per secret (value on
   stdin). If one fails it stops, names the secrets already created, and keeps the encrypted
   copy.

It ends with the names created and the path of the encrypted copy. It never prints a value,
never passes one as an argument and never reads `secrets/`.

### Stop cases

| Existing secrets of that Swarm | What happens |
|---|---|
| None | All are created. |
| All, with label `clingrove.env=<env>` | Nothing to do, exit 0. |
| Any with another or no `clingrove.env` label | Stop (exit 1): made for another environment or by hand. |
| Some missing, none of them `mq_*` or `rabbitmq_definitions` | Only the missing ones are created; the new encrypted copy holds only them. |
| Some missing, one of them `mq_*` or `rabbitmq_definitions` | Stop (exit 1). To recover: `docker stack rm clingrove`, remove every `mq_*` secret and `rabbitmq_definitions` of that environment, run the script again (new RabbitMQ passwords for all users; RabbitMQ imports the definitions at every start), then deploy. |

### Tests

`make secrets-test` (in `make ci`) runs the checks that need no Swarm and no age.
`make secrets-test-swarm` runs all of them on this machine with the environment `test`
(single-node Swarm, age on PATH, local stack stopped) with a throwaway key pair, and removes
only the secrets labelled `clingrove.env=test` afterwards.

## Where to keep the private key and the encrypted copy

- **Private key**: in the team's password manager or on an offline medium. Never in this
  repo, **never on the server**, never next to the database backups.
- **Encrypted copy** (`.age`): in a second place that is **not the server** and **not where the
  database backups are** (whoever has a backup and the copy and the key has everything). Keep
  every copy: a partial run writes a copy with only the new values.
- Without the private key the copy cannot be opened. Without the copy, the values exist only
  inside the Swarm and its containers.

## How to read a password

a) **Laptop, dev stack**: the file in `secrets/`:

```bash
cat secrets/<name>
```

b) **Server, from the encrypted copy, on your laptop**:

```bash
age -d -i <private key file> <file>.age | tar -xO grafana_admin
```

c) **Server, from a running container that uses the secret** (on the node that runs it):

```bash
docker exec $(docker ps -q -f name=clingrove_<service>) cat /run/secrets/<name>
```

Swarm itself never shows a value: `docker secret inspect` shows only the name, labels and
dates. (b) and (c) show the **generated** password, not one changed later inside Grafana or
Keycloak. The age private key must **never be copied to the server**: read (b) on your laptop.

## Open decisions

- **Staging and production cannot share one Swarm with these names.** Secret names are
  global in a Swarm and the stack uses fixed names (`postgres_password`, ...). The script
  stops when a secret has another environment's label. Each environment needs its own Swarm,
  or the stack needs per-environment names.
- **The SMTP password is not covered.** `SMTP_AUTH=true` still needs a secret and an
  entrypoint change ([Production stack](stack.md#environment-variables)); it is not in
  `secrets.manifest` and this script does not create it.
