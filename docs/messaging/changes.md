# Messaging (RabbitMQ): Looking inside and changing

The management page, changing a password, adding a service. Part of [Messaging
(RabbitMQ)](README.md) in the [clingrove-infra docs](../overview.md).

**Contents**

- [How to look inside RabbitMQ](#how-to-look-inside-rabbitmq)
- [Changing a password or adding a service](#changing-a-password-or-adding-a-service)
- [A service's permissions](#a-services-permissions)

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

## A service's permissions

Each service's RabbitMQ user may do anything in vhost `clingrove` (`.*` for configure,
write and read) unless `config/rabbitmq/permissions.txt` narrows it. One line per service:

```text
<key> <configure> <write> <read>
```

`<key>` is the service's key from `db/services.txt` (`tenant_admin`, `patient`); each rule
is a RabbitMQ regex, written as is. `scripts/render-rabbitmq-definitions.sh` puts them in
the definitions file. Which operation needs which rule, and a template line: [Adding a
business service: RabbitMQ permissions](../services/new-service.md#step-4-rabbitmq-permissions).

Apply a change:

1. `make rabbit-definitions`: writes the definitions file again.
2. `docker compose up -d --force-recreate rabbitmq`: RabbitMQ imports the file only when it
   starts. Recreate it rather than `restart`: a restarted container may keep the old file.
3. Check: `docker compose exec rabbitmq rabbitmqctl list_permissions -p clingrove`.
4. Restart the service.

A missing right shows when the service starts:
`ACCESS_REFUSED - configure access to exchange '…' in vhost 'clingrove' refused for user
'<key>_svc'` (or `write`, `read`).
