# Secrets on a server (Docker Swarm)

`scripts/stack/create-secrets.sh` (CLG-254) creates the Docker secrets of the stack
(`stack/stack.yml`) on a staging or production Swarm, with **new** values. It saves an
encrypted copy of every value first, then creates the secrets.
`scripts/stack/restore-secrets.sh` (CLG-255) creates them again from those copies, and
[Changing a secret](#changing-a-secret) shows how to replace a value on a running stack.
`compose.yml` and the dev secrets in `secrets/` are not used and not changed.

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
   per secret named exactly like it, plus `clingrove.env` holding the environment name, encrypted
   to the recipient. It never overwrites a file.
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
only the secrets labelled `clingrove.env=test` afterwards. Both cover restore-secrets.sh too
(CLG-255): create, remove, restore with the sha256 of every mounted value compared before and
after, and its stop cases.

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

## Restoring the secrets

`scripts/stack/restore-secrets.sh` (CLG-255) creates the Docker secrets again from the
encrypted copies, with the values they hold. Use it for a new server, a Swarm that was
rebuilt, or secrets removed by mistake.

```bash
docker context use clingrove-staging        # the target Swarm; the script shows it before it asks
scripts/stack/restore-secrets.sh staging \
  --identity /path/to/clingrove-staging.agekey \
  --from /path/to/clingrove-secrets-staging-20261221T101500Z.age \
  --from /path/to/clingrove-secrets-staging-20270110T093000Z.age   # --from can be repeated
```

Give every copy that holds a current value: the full copy and the partial ones written later
(a new secret, a new field key). After a [change](#changing-a-secret) give the new full copy
instead of the older ones: the script stops when two copies hold different values for one name.

1. It checks, and creates nothing if a check fails: the secrets of `stack/stack.yml` as in
   create-secrets.sh; the private key file exists and is **outside this repo**; every `--from`
   file exists; age, openssl, jq, tar and docker are installed; Docker answers and is a Swarm
   manager.
2. It decrypts every copy into a private temporary folder (as create-secrets.sh, removed on
   every exit, Ctrl+C included) and checks everything before it creates anything (see
   [Restore stop cases](#restore-stop-cases)).
3. Existing secrets with another or no `clingrove.env` label stop it. The others are **kept, not
   compared**: Swarm never returns a value, so the script cannot tell whether one differs
   from the copy.
4. It shows the Docker context, the server name, the environment, the names to create and to
   keep, and goes on only after you type the environment name.
5. `docker secret create --label clingrove.env=<env> <name> -` per missing name of the copies
   (value on stdin). If one fails or the run is interrupted, it names the secrets already
   created; run it again to create the rest.

It ends with the names created, the names kept (not compared) and the secrets of
`stack/stack.yml` still missing (in no copy). It never prints a value and never passes one as an
argument.

### Restore stop cases

Each stops with exit 1 and creates nothing.

| Case | Message |
|---|---|
| Wrong private key, damaged or cut-off copy | `cannot decrypt <file>` |
| A copy holds folders, links or a name that is not a secret name | `holds something other than plain files`, `is not a secret name` |
| A copy has no `clingrove.env` (made before CLG-255) | `does not state its environment` |
| A copy of another environment | `is a copy of 'staging', not 'production'` |
| A name that is not a server secret of `secrets.manifest` (e.g. `kc_dev_user_password`), or an empty value | `is not a server secret`, `holds an empty value` |
| Two copies with different values for one name | `<name> differs between <copy> and <copy>` |
| `rabbitmq_definitions` does not hold the hash of an `mq_*` value of the copies | `the copies come from different runs` |
| An existing secret with another or no `clingrove.env` label | as create-secrets.sh |
| You type anything but the environment name | `you typed '...'` |

A copy made before CLG-255 has no `clingrove.env`. To use one, add it yourself in a private
folder (`umask 077`, then decrypt, `printf '%s' staging > clingrove.env`, tar and encrypt
again) only when you know which environment it was made for.

## Restore on a new server

Secrets first, then the database.

1. Set up the Swarm and a Docker context for its manager.
2. `scripts/stack/restore-secrets.sh <env> --identity ... --from ...` with every copy of that
   environment (see above). **Never run create-secrets.sh** on a server that gets its data
   back: new `*_field_key` and `*_blind_key` values make every encrypted column unreadable and
   every blind index useless, and new `db_*` values do not match the roles in the backup.
3. Deploy the stack (`docker stack deploy`, [Production stack](stack.md)). On its empty volume
   postgres runs `db/bootstrap.sh`: every database and role, with the restored `db_*`
   passwords. RabbitMQ imports `rabbitmq_definitions` with the restored `mq_*` hashes.
4. Restore the database backup into the per-service databases and `keycloak`. This repo has no
   backup or restore procedure yet (see [Open decisions](#open-decisions)); whatever it is, run
   the bootstrap again afterwards so the role passwords are the restored secrets again:
   `docker exec $(docker ps -q -f name=clingrove_postgres) /clingrove-db/bootstrap.sh`.
5. Restart the services that started before the data was back (`docker service update --force`).

The Keycloak database in the backup holds the `kcadmin` password and the client secrets as
they were at backup time: a backup older than a change of `kc_admin` or a client secret needs the
copy from before that change, or the change done again.

## Changing a secret

Swarm secrets cannot be changed, and `stack/stack.yml` uses fixed names. A value is replaced
by moving the services to a second secret, `<name>-next`, with the new value, then creating
`<name>` again with that value and moving them back. Each service that uses it restarts twice;
`stack/stack.yml` stays as it is, and a later `docker stack deploy` changes nothing.
The commands are for a Linux shell or Git Bash, on a manager of the target Swarm.

Who uses what (checked in this repo and, read-only, in the service repos on 2026-12-21):

| Secret | Read by | When |
|---|---|---|
| `db_<svc>_*`, `db_tenant_admin_registry`, `db_keycloak` | postgres (`db/bootstrap.sh` sets the role password); tenant-admin, patient, keycloak log in with theirs | bootstrap: first start (empty volume) or when run by hand; services: at start |
| `postgres_password` | postgres (`POSTGRES_PASSWORD_FILE`) | first start only |
| `mq_<svc>`, `mq_admin` | `rabbitmq_definitions` (hash, imported at every RabbitMQ start); tenant-admin and patient log in with theirs | at start |
| `kc_admin` | keycloak (`KC_BOOTSTRAP_ADMIN_PASSWORD`), keycloak-config (logs in as `kcadmin`) | keycloak: only while the master realm has no admin (Keycloak behaviour); keycloak-config: every run |
| `grafana_admin` | grafana (`GF_SECURITY_ADMIN_PASSWORD__FILE`) | first start only (empty volume) |
| `kc_tenant_admin_client_secret`, `kc_patient_client_secret` | keycloak-config sets the client secret (clingrove-keycloak `realm/base/50-clients.yaml`); tenant-admin and patient use it | every keycloak-config run; services: at start |
| `*_field_key`, `*_blind_key` | tenant-admin, patient, through clingrove-platform-data (`clingrove.data.crypto.*`) | at start; a missing or wrong key fails the start |
| `patient_intake_key`, `patient_intake_session_key`, `patient_captcha_key` | patient (`clingrove.patient.intake.*`, `captcha.key-file`) | at start |

### The working folder

Every change starts with the current values in a private folder on your laptop (Git Bash or
Linux), from the copies you would give restore-secrets.sh. Never print them.

```bash
umask 077
w=$(mktemp -d); mkdir "$w/values" "$w/next"
for c in <copy>.age ...; do age -d -i <private key file> "$c" | tar -C "$w/values" -xf -; done
. scripts/secrets-lib.sh
secrets_gen_value password >"$w/next/<name>"     # key32 for a :key32 name
```

Remove it at the end: `rm -rf "$w"`.

### Replacing a value

For one secret `<name>` with the new value in `$w/next/<name>` and `<env>` the environment. Move
the services **one at a time, in the order its section gives**: the step that makes the new
value count (the bootstrap, ...) comes between them, not after all of them.

```bash
export MSYS_NO_PATHCONV=1      # Git Bash only: keeps /run/..., /etc/... and /clingrove-db/... as they are
docker secret create --label clingrove.env=<env> <name>-next - <"$w/next/<name>"

# 1st restart of each service, in the section's order: the new value under the old name.
docker service update --detach=false --secret-rm <name> \
  --secret-add source=<name>-next,target=<name> clingrove_<service>
docker service inspect clingrove_<service> --format '{{.UpdateStatus.State}}'   # must be: completed

docker secret rm <name>                          # refused while a service still uses it
docker secret create --label clingrove.env=<env> <name> - <"$w/next/<name>"

# 2nd restart of each service: back to the name stack.yml uses (same value).
docker service update --detach=false --secret-rm <name>-next \
  --secret-add source=<name>,target=<name> clingrove_<service>
docker secret rm <name>-next
```

Every service but postgres, rabbitmq, keycloak and keycloak-config has `failure_action: rollback`: if the
new task does not start (for example a database password that postgres does not know yet),
Swarm puts the old spec back and the state is `rollback_completed`; `docker service update` itself
does not fail. Check the state after every update; on a rollback, do the missing step, then
the update again.

`rabbitmq_definitions` is mounted at another path: there use
`--secret-add source=...,target=/etc/rabbitmq/definitions.json,mode=0444`.

### New encrypted copy

After every change, write a new **full** copy: all current values, the new one included.
Keep the old copy for going back, but do not give both to restore-secrets.sh.

```bash
cp "$w/next/"* "$w/values/"                     # the new values over the old ones
printf '%s' <env> >"$w/values/clingrove.env"
( cd "$w/values" && tar --owner=0 --group=0 --numeric-owner --mode=0600 -cf - * ) |
  age -r <age public key> >/path/outside/the/repo/clingrove-secrets-<env>-$(date -u +%Y%m%dT%H%M%SZ).age
rm -rf "$w"
```

### Going back

The old copy holds the old values. Put an old value in `$w/next/<name>` and replace it the same
way, then use the old copy again (or write a new full copy).

### db_* (database roles)

Postgres keeps the role password; the secret only reaches it when `db/bootstrap.sh` runs.
Carried out on the local Swarm for `db_patient_app` and back (CLG-255, 2026-12-21).

1. Working folder, new password in `$w/next/db_<role>`, `<name>-next` created.
2. Move **postgres** to `<name>-next`.
3. `docker exec $(docker ps -q -f name=clingrove_postgres) /clingrove-db/bootstrap.sh`: it sets every
   role password from `/run/secrets` (the others stay the same) and changes no data.
4. Move the service that logs in with it: `tenant-admin` (`db_tenant_admin_*`), `patient`
   (`db_patient_*`), `keycloak` (`db_keycloak`). Before step 3 its new task fails
   (`password authentication failed`) and Swarm rolls it back. The roles of services not in the
   stack yet (scheduling, clinical, billing, document, notification, audit, reporting) are used
   by postgres only: skip this step.
5. Back to `<name>`: postgres, then the service. No bootstrap needed (same value).
6. New encrypted copy.

Downtime (measured locally): each postgres update about 15 s, during which every service loses
its database connections and reconnects; each patient update about 25 s (`stop-first`: patient is
down meanwhile). Between steps 3 and 4 the service's new database connections fail; its open
ones keep working. Users notice: errors in the clinic and platform apps for some seconds at
each postgres update and while the service restarts; for `db_keycloak`, no login while Keycloak
restarts. Going back: the same with the old value (carried out locally: works).

`postgres_password` is read only by the first start; nothing in the stack logs in with it.
Changing the secret does not change the password of an existing database (that needs
`ALTER ROLE postgres`, not covered here).

### mq_* (RabbitMQ users)

RabbitMQ keeps only the hashes from `rabbitmq_definitions`, imported at every start (an existing
user gets the new password: seen locally), so a new `mq_*` value always comes with a new
`rabbitmq_definitions`, rendered from **all** `mq_*` values. Carried out on the local Swarm for
`mq_patient` and back (CLG-255, 2026-12-21).

1. Working folder, new password in `$w/next/mq_<svc>`, then render the definitions from the
   current values with that one replaced:
   ```bash
   mkdir "$w/mq" "$w/rabbit" && cp "$w/values/"mq_* "$w/mq/" && cp "$w/next/mq_<svc>" "$w/mq/"
   bash scripts/render-rabbitmq-definitions.sh --secrets-dir "$w/mq" --out-dir "$w/rabbit" >/dev/null
   mv "$w/rabbit/rabbitmq-definitions.json" "$w/next/rabbitmq_definitions"; rm -rf "$w/mq" "$w/rabbit"
   ```
   Create `rabbitmq_definitions-next` and `mq_<svc>-next`.
2. Move **rabbitmq** to `rabbitmq_definitions-next` (target `/etc/rabbitmq/definitions.json`, mode
   `0444`): at its start RabbitMQ sets the new password.
3. Move the service that logs in with it (`tenant-admin` or `patient`) to `mq_<svc>-next`. For
   `mq_admin` and the services not in the stack yet: skip this step.
4. Recreate both names, then back: rabbitmq, then the service.
5. New encrypted copy.

Downtime (measured locally): each rabbitmq update about 20 s (every service loses the broker and
reconnects); each patient update 20 to 30 s. Between steps 2 and 3 the service cannot log in to
RabbitMQ (`ACCESS_REFUSED` in its log, `/actuator/health` DOWN); its readiness check, which
Swarm uses, stays up, so it is not restarted. Users notice: errors while the service restarts;
events wait in the outbox (clingrove-platform-messaging) and are sent once it is connected again.
Going back: the same with the old value and definitions rendered from it (carried out locally:
works).

### kc_admin

The password of `kcadmin` lives in the Keycloak database. Keycloak reads `kc_admin` only to
create the bootstrap admin when the master realm has none (Keycloak's behaviour, not code in
these repos), so changing the secret alone changes nothing; keycloak-config logs in with it at
every run.

1. Working folder, new password in `$w/next/kc_admin`.
2. Set it as `kcadmin`'s password in the admin console (master realm, Users, `kcadmin`,
   Credentials, Reset password, Temporary off), from the file, without saving it elsewhere.
3. Replace the value on `keycloak` and `keycloak-config` (keycloak-config imports the realm again:
   no change).
4. New encrypted copy. `apply-admin-permissions.sh` (clingrove-keycloak) needs the new value too
   (`CLINGROVE_KC_ADMIN_PASSWORD_FILE`).

Downtime: Keycloak restarts twice (about a minute each): no login or token refresh meanwhile.
Users notice: login errors during the restarts. Going back: set the old password in the console,
then the same.

### grafana_admin

Grafana reads it only at its first start; the password lives in the Grafana volume.

1. Working folder, new password in `$w/next/grafana_admin`.
2. `docker exec -i $(docker ps -q -f name=clingrove_grafana) grafana cli admin reset-admin-password --password-from-stdin <"$w/next/grafana_admin"`
   (Grafana's CLI; not tried here).
3. Replace the value on `grafana` so a restore starts with the same password. New encrypted copy.

Downtime: Grafana restarts twice; only operators notice. Going back: the same with the old
value.

### Keycloak client secrets

`kc_tenant_admin_client_secret`, `kc_patient_client_secret`. keycloak-config writes the secret into
the client at every run (`secret: "$(env:KC_..._CLIENT_SECRET)"` in clingrove-keycloak
`realm/base/50-clients.yaml`); tenant-admin uses it for the Keycloak Admin API (logins,
invites), patient for its own token to clingrove-ocr (ID card scan). That keycloak-config-cli
overwrites the secret of an existing client is decided in clingrove-keycloak and the tool; not
tried here.

1. Working folder, new value in `$w/next/<name>` (password format).
2. Replace the value on `keycloak-config` first (it imports, Keycloak now has the new secret), then
   on `tenant-admin` or `patient`.
3. New encrypted copy.

Downtime: between the import and the service's restart the service cannot get a new token:
tenant-admin's user management and invites fail, patient's ID card scan fails. The service
restarts twice. Users notice: errors in those screens for a minute or two. Going back: the same
with the old value.

### Field keys

`tenant_admin_field_key`, `patient_field_key`. The data lib (clingrove-platform-data) accepts several
keys by id (`clingrove.data.crypto.field-keys.<id>`) and one current key
(`current-field-key`) for new values; every stored value names its key id
(`v1:<id>:...`). Both services set `field-keys.k1` and `current-field-key=k1` in their
`application.yml`.

**Never replace the value of a field key, and never remove an old key while data still uses
it**: every value written with it fails to decrypt (`FieldDecryptionException`). Nothing in the
lib or the services re-encrypts old values, so today an old key is needed for good.

To change keys, add one:

1. In this repo: a new manifest name (e.g. `patient_field_key_k2:key32`), the secret in
   `stack/stack.yml` (top-level and on the service), and on the service
   `CLINGROVE_DATA_CRYPTO_FIELDKEYS_K2: /run/secrets/patient_field_key_k2` and
   `CLINGROVE_DATA_CRYPTO_CURRENTFIELDKEY: k2` (Spring Boot binds these to the map and merges
   `k1` from `application.yml`; not tried here). Keep `k1` mounted.
2. `scripts/stack/create-secrets.sh <env> ...` creates only the new name and writes a copy with only
   it: keep it with the other copies (restore takes both).
3. Deploy. The service restarts once.

Users notice nothing beyond the restart. Going back: `current-field-key` back to `k1`, keeping
`k2` mounted (values written with it still need it).

### Blind keys

`tenant_admin_blind_key`, `patient_blind_key`: one HMAC-SHA256 key per service
(`clingrove.data.crypto.blind-key`) for the exact-match index of encrypted columns (national ID;
in patient also the match key of children without ID). A new value makes every stored index
stop matching: lookups find nothing and duplicates get created. Recomputing the index needs
the decrypted values, so **changing a blind key needs a service change** (a reindex in the
service, decided in its repo). Do not replace one without it.

### Patient intake, session and captcha keys

One key each, read at start; patient accepts no old key next to it (checked in clingrove-patient).

| Secret | What it signs | Users notice after a change |
|---|---|---|
| `patient_intake_key` | the center token in every printed check-in QR code (HMAC) | **every printed QR code stops working** (`intake.token-invalid`): print every center's QR code again |
| `patient_intake_session_key` | the intake session (HS256 token, 30 minutes) | patients in the middle of a check-in start again |
| `patient_captcha_key` | the CAPTCHA challenges (5 minutes) | a challenge shown before the change fails; the patient solves a new one (whether the intake app asks again by itself is decided in clingrove-web, not checked) |

Steps: working folder, new key32 values in `$w/next/`, replace each on `patient` (several at once:
one `docker service update` with several `--secret-rm`/`--secret-add`), new encrypted copy.
Downtime: patient restarts twice. Going back: the same with the old value; with the old intake
key, the old printed QR codes work again.

## Open decisions

- **Staging and production cannot share one Swarm with these names.** Secret names are
  global in a Swarm and the stack uses fixed names (`postgres_password`, ...). The script
  stops when a secret has another environment's label. Each environment needs its own Swarm,
  or the stack needs per-environment names.
- **The SMTP password is not covered.** `SMTP_AUTH=true` still needs a secret and an
  entrypoint change ([Production stack](stack.md#environment-variables)); it is not in
  `secrets.manifest` and this script does not create it.
- **No database backup or restore procedure yet.** [Restore on a new server](#restore-on-a-new-server)
  gives the order (secrets first, then the database), not how the backup is made or loaded.
