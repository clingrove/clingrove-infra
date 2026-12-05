# Messaging (RabbitMQ): Users

The users file, and one user followed from start to end. Part of [Messaging
(RabbitMQ)](README.md) in the [clingrove-infra docs](../overview.md).

**Contents**

- [The users file](#the-users-file)
- [One user from start to end](#one-user-from-start-to-end)
  - [Step 1: the service name in `db/services.txt` (arrow 1)](#step-1-the-service-name-in-dbservicestxt-arrow-1)
  - [Step 2: `make rabbit-definitions` writes the file (arrows 2–6)](#step-2-make-rabbit-definitions-writes-the-file-arrows-26)
  - [Step 3: RabbitMQ loads the file (arrows 7–9)](#step-3-rabbitmq-loads-the-file-arrows-79)
  - [Step 4: the service logs in (arrows 10–13)](#step-4-the-service-logs-in-arrows-1013)

## The users file

**RabbitMQ needs a list of who may log in.** Each service gets its own RabbitMQ user,
for example `tenant_admin_svc` for tenant-admin. RabbitMQ reads that list from one file
every time it starts: `generated/rabbitmq-definitions.json`. `make rabbit-definitions`
writes that file.

Four files are involved:

| File | Who writes it | What it holds | In git? |
|---|---|---|---|
| `db/services.txt` | People, in this repo | The service names, one per line | Yes |
| `secrets/mq_<service>` | `make init` | Each service's RabbitMQ password | **No** |
| `generated/rabbitmq-definitions.json` | `make rabbit-definitions` | Users, password **hashes**, vhost, permissions | **No** |
| `config/rabbitmq/rabbitmq.conf` | People, in this repo | Tells RabbitMQ to load that file at start | Yes |

## One user from start to end

The example below follows one RabbitMQ user from start to end: `tenant_admin_svc`, the
user tenant-admin logs in with.

```mermaid
sequenceDiagram
  autonumber
  actor You
  participant SV as db/services.txt
  participant M as make
  participant S as secrets/ folder
  participant G as generated/ file
  participant R as rabbitmq
  participant T as tenant-admin

  Note over You,SV: Step 1: the service name
  You->>SV: add the line tenant_admin

  Note over You,G: Step 2: write the file
  You->>M: make up-apps
  M->>S: check-secrets: is every file there?
  activate M
  Note right of M: runs scripts/render-rabbitmq-definitions.sh
  M->>SV: read the service names
  M->>S: read mq_tenant_admin
  M->>G: write user tenant_admin_svc with the password hash
  deactivate M

  Note over M,R: Step 3: RabbitMQ loads it
  M->>R: start (file shared read-only)
  R->>G: read the definitions
  R->>R: create users, vhost clingrove, permissions

  Note over M,T: Step 4: the service logs in
  M->>T: start (gets /run/secrets/mq_tenant_admin)
  T->>S: read mq_tenant_admin
  T->>R: log in as tenant_admin_svc with that password
  R-->>T: hash matches, login OK
```

### Step 1: the service name in `db/services.txt` (arrow 1)

Someone adds the service, one line:

```text
tenant_admin
```

The same name gives the RabbitMQ user `tenant_admin_svc`, and its password secret
`mq_tenant_admin` in `secrets.manifest`. `make init` creates that password file, as in
[Secrets](../secrets/README.md).

### Step 2: `make rabbit-definitions` writes the file (arrows 2–6)

You run `make up-apps` (or `make up`). Its first step is `rabbit-definitions`, which
first runs `check-secrets`, then `scripts/render-rabbitmq-definitions.sh`. The script
reads the service names and each `secrets/mq_<service>` file, and prints:

```text
wrote generated/rabbitmq-definitions.json (10 users, vhost clingrove)
```

10 users: `clingrove_admin` (the administrator, password `mq_admin`), plus one
`<service>_svc` per line of `db/services.txt`.

The file holds **hashes**, not passwords. A hash is a scrambled form of the password
that RabbitMQ can check against but that can't be turned back into the password. Part
of the file:

```json
{"name": "tenant_admin_svc", "password_hash": "<hash of mq_tenant_admin>", ...}
```

It's still built from your secrets, so it lives in `generated/`, which isn't in git.

### Step 3: RabbitMQ loads the file (arrows 7–9)

`compose.yml` shares the file with RabbitMQ, read-only:

```yaml
  rabbitmq:
    volumes:
      - ./config/rabbitmq/rabbitmq.conf:/etc/rabbitmq/rabbitmq.conf:ro
      - ./generated/rabbitmq-definitions.json:/etc/rabbitmq/definitions.json:ro
```

`rabbitmq.conf` has one line that matters: `load_definitions = /etc/rabbitmq/definitions.json`.
So at **every** start, RabbitMQ creates or updates the users, the vhost `clingrove` (the
space where all Clingrove messages live), and the permission for each user to use it.

The file defines no queues or exchanges. Each service creates its own when it starts.

### Step 4: the service logs in (arrows 10–13)

`compose.yml` gives tenant-admin the plain password, as a secret:

```yaml
services:
  tenant-admin:
    environment:
      RABBITMQ_HOST: rabbitmq
      RABBITMQ_PORT: "5672"
    secrets:
      - mq_tenant_admin
```

tenant-admin reads `/run/secrets/mq_tenant_admin` and logs in as `tenant_admin_svc`.
RabbitMQ hashes the password it receives and compares it with the stored hash. They
match, so the login works.
