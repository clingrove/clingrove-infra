# Messaging (RabbitMQ): Looking inside and changing

The management page, changing a password, adding a service. Part of [Messaging
(RabbitMQ)](README.md) in the [clingrove-infra docs](../overview.md).

**Contents**

- [How to look inside RabbitMQ](#how-to-look-inside-rabbitmq)
- [Changing a password or adding a service](#changing-a-password-or-adding-a-service)

## How to look inside RabbitMQ

Open the management page at <http://127.0.0.1:15672> and log in as `clingrove_admin`.
The password is in `secrets/mq_admin`:

```text
type secrets\mq_admin                # cmd
Get-Content secrets\mq_admin         # PowerShell
cat secrets/mq_admin                 # Git Bash
```

The **Admin** tab lists the users, the **Queues and Streams** tab the queues the
services created.

## Changing a password or adding a service

1. Delete `secrets/mq_<service>` (to change a password) or add a line to
   `db/services.txt` and `mq_<service>` to `secrets.manifest` (to add a service).
2. `make init`: creates the missing password file.
3. `make up`: writes the definitions file again.
4. `docker compose restart rabbitmq`: RabbitMQ reads the file only when it starts, and
   `make up` doesn't restart a RabbitMQ that is already running.
5. Restart the service so it reads its new password, e.g. `make down-apps`, then
   `make up-apps`.
