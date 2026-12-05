# Database (PostgreSQL): Logging in

Logging in with psql or a desktop tool. Part of [Database (PostgreSQL)](README.md) in
the [clingrove-infra docs](../overview.md).

## Logging in

The value is in the file. Print it in your own terminal:

```text
type secrets\db_tenant_admin_app                # cmd
Get-Content secrets\db_tenant_admin_app         # PowerShell
cat secrets/db_tenant_admin_app                 # Git Bash
```

Then log in:

| You want | How | Password needed? |
|---|---|---|
| Look around as the superuser | `make psql` | No: it runs inside the container |
| Log in as the service's own login (what tenant-admin sees) | The two commands below | Read from the file for you: nothing to paste or show |
| Use a desktop tool (DBeaver, pgAdmin…) | Host `127.0.0.1`, port `5432`, user `tenant_admin_app`, database `clingrove_tenant_admin` | Yes: paste the value of the file |

**Log in as `tenant_admin_app`.** First open a shell inside the postgres container. This
works the same in cmd, PowerShell and Git Bash:

```text
docker compose exec postgres bash
```

Then, at the container's prompt, run:

```bash
PGPASSWORD="$(cat /clingrove-secrets/db_tenant_admin_app)" psql -h 127.0.0.1 -U tenant_admin_app -d clingrove_tenant_admin
```

It reads the password from the shared folder and logs in as `tenant_admin_app`, the
same way `tests/db-isolation.sh` does. Type `\q` to leave psql, then `exit` to leave the
container.

Why two commands: each Windows terminal handles quotes differently, so a one-line
version breaks in one of them. For example, cmd doesn't treat `'...'` as quotes and
fails with `Unterminated quoted string`. Once you're inside the container, it's always
the same Linux shell.

Name pattern: the secret `db_<login>` holds the password of the database login
`<login>`. For example, `db_keycloak` is the password of `keycloak`, and
`postgres_password` is the password of `postgres`.

If another PostgreSQL is installed on your machine and uses port 5432, a desktop tool
reaches that one instead. The `docker compose exec` command always reaches the stack's
postgres.

These are local dev values. Even so, don't paste them into chats, tickets or commits.

Commands to try once you're in psql: `\conninfo` (who am I), `\dt` (tables), `\d <table>`
(columns), `\du` (logins), `\q` (leave).
