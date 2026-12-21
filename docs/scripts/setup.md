# Scripts: Setup scripts

The three scripts that run on your machine to check and prepare the stack. Part of
[Scripts](README.md) in the [clingrove-infra docs](../overview.md).

**Contents**

- [doctor.sh](#doctorsh)
- [init-secrets.sh](#init-secretssh)
- [render-rabbitmq-definitions.sh](#render-rabbitmq-definitionssh)

## doctor.sh

`scripts/doctor.sh`, run by **`make doctor`**. Checks your machine before you start.
**Changes nothing.**

| It checks | A failure says |
|---|---|
| `docker` is installed, and Docker is running | Install Docker, or start Docker Desktop |
| `docker compose` is version 2 | Update Docker |
| `make`, `openssl`, `jq` and `curl` are installed | How to install each, per system |
| Ports 5432, 5672, 15672, 8180 and 3000 on `127.0.0.1` | Free, used by this stack (and by which service), or used by another program |

It prints one line per check and a fix for each failure. It ends with
`doctor: all checks passed`, or exits with an error.

## init-secrets.sh

`scripts/init-secrets.sh`, run by **`make init`**. Creates the secret files.

| Reads | Writes |
|---|---|
| `secrets.manifest`: one name per line | `secrets/<name>`, one file per missing name |

For each name:

- **The file exists:** it's kept, and the script prints `kept <name>`.
- **It doesn't:** a random value is written, and the script prints `created <name>`.
  - A plain name gets 32 random letters and digits.
  - A name ending in `:key32` gets 32 random bytes in base64 (44 characters), in a file
    named without `:key32`.
  - A name ending in `:dev` is created the same way (file named without `:dev`); it is a
    dev-only secret that `scripts/stack/create-secrets.sh` never creates on a server.

The `secrets/` folder and each file are readable only by you. Values are never printed.
A name with characters other than `a-z`, `0-9` and `_` stops it with an error.

More: [Secrets](../secrets/README.md).

## render-rabbitmq-definitions.sh

`scripts/render-rabbitmq-definitions.sh`, run by **`make rabbit-definitions`**, which
`make up`, `up-obs` and `up-apps` run first. Writes RabbitMQ's users file.

| Reads | Writes |
|---|---|
| `db/services.txt`, and `secrets/mq_admin` plus one `secrets/mq_<service>` per service | `generated/rabbitmq-definitions.json` |

The file holds:

- the user `clingrove_admin` (administrator), and one `<service>_svc` per service;
- each password as a **hash**, never in plain text;
- the vhost `clingrove`, and each user's permission on it.

It defines no queues or exchanges: each service creates its own.

It writes to a temporary file first, then replaces the old one, so RabbitMQ never sees a
half-written file. The file is readable only by you. CI makes it readable by everyone
(`RABBITMQ_DEFINITIONS_MODE=644`), because there the RabbitMQ container runs as another
user. It ends with `wrote generated/rabbitmq-definitions.json (10 users, vhost clingrove)`.

Needs `bash` and `openssl`. More: [Messaging: users](../messaging/users.md).
