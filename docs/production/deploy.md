# Deploying to staging

One command puts a tagged version of this repo on the staging server, checks it, and goes back to
the last version that worked if something fails (CLG-268).

Each step in detail, with a diagram: [How a staging deploy works](deploy-how-it-works.md).

**Contents**

- [What the command does](#what-the-command-does)
- [Before the first deploy](#before-the-first-deploy)
- [First deploy](#first-deploy)
- [Update](#update)
- [When a deploy fails](#when-a-deploy-fails)
- [Going back by hand](#going-back-by-hand)
- [The log](#the-log)
- [Folders on the server](#folders-on-the-server)
- [Common problems](#common-problems)

## What the command does

```bash
make deploy-staging VERSION=1.4.0 STAGING_SSH=<ssh target>
```

On your laptop (`scripts/stack/deploy.sh`):

1. Takes the files from the tag `v1.4.0`, never from your working folder. The tag must be on GitHub.
2. Checks your settings, `stack/env/staging.env`, and runs the checks of `make stack-check` on the
   tagged files.
3. Adds the Keycloak permissions script from `../clingrove-keycloak`, from the tag of the pinned
   Keycloak image.
4. Sends everything to the server and starts the server side.

On the server (`scripts/stack/deploy-remote.sh`):

1. Refuses a second deploy while one is running.
2. Checks the Swarm, the secrets, ports 80 and 443 and the free disk space.
3. Downloads all images. Until here nothing has changed.
4. Deploys the stack, loads the realm (`keycloak-config`), sets the Keycloak permissions and checks
   the database.
5. Waits until every service is healthy and runs exactly the image of this version.
6. Opens the four addresses through Caddy, on the server itself.

If your connection drops, the deploy goes on on the server. The command connects again by itself and
shows the rest. Ctrl+C stops only the watching, not the deploy.

Loki, Alloy and Grafana do not run on staging, to save memory: use `docker service logs`. The memory
limits of the other services add up to 8320 MiB. That is about all of a server with 8 GB. Limits are
not reserved, so it starts, but watch `free -m` and `docker stats`.

## Before the first deploy

1. **The server** is a Swarm manager, is logged in to GHCR (`docker login ghcr.io`), and has `jq` and
   `curl` (`apt install jq curl`).
2. **DNS and ports.** The four host names point to the server, and ports 80 and 443 are open from
   the internet: [What Let's Encrypt needs](proxy.md#what-lets-encrypt-needs). No other program may
   use ports 80 and 443 on the server, also not another project: `ss -ltnp` shows who does.
3. **Secrets.** On your laptop, with a Docker context for the server:

   ```bash
   docker context create clingrove-staging --docker "host=ssh://<ssh target>"
   docker context use clingrove-staging
   scripts/stack/create-secrets.sh staging --recipient age1... --out <folder outside this repo>
   docker context use default          # do not forget this one
   ```

   It writes one encrypted file, `clingrove-secrets-staging-<time>.age`. **Keep that file in a second
   place that is not the server and not where the database backups are. Keep the private key in the
   password manager.** Without them the secrets cannot be made again on a new server. Details:
   [Secrets on a server](secrets.md).
4. **Settings.** Copy `stack/env/staging.env.example` to `stack/env/staging.env` and fill it in. It is
   not in git. Start with `TLS_MODE=letsencrypt-staging` (practice certificates).
5. **STAGING_SSH** is what you type after `ssh`: a name from `~/.ssh/config`, or `user@server`. Do not
   write it in this repo. The command connects a few times: use a key, with `ssh-agent` if the key has
   a password.

## First deploy

```bash
make deploy-staging VERSION=1.4.0 STAGING_SSH=<ssh target>
```

The first time takes longer: all images are downloaded and the databases are created. The last line
says `PASS`.

Then:

1. Create the first Super User: [Keycloak setup, step 2](keycloak-setup.md#step-2-a-super-user), in
   the release folder on the server (`cd /opt/clingrove/releases/1.4.0`). Step 1, the permissions,
   is done by the deploy.
2. When the practice certificates work, set `TLS_MODE=letsencrypt` and deploy the same version again.

If a first deploy fails, there is no version to go back to. Nothing is tried again and nothing is
removed, so you can look at it. Fix the cause and run the same command again.

## Update

The same command with the new version. The same version again is fine too: do that after a change in
`stack/env/staging.env`.

A service that changes is stopped before its new container starts, so expect a short break.

## When a deploy fails

The command shows the tasks and the last log lines of the services that failed. Passwords, tokens,
email addresses, long numbers and Arabic text are masked in them. That is a safety net, not a
guarantee: look before you paste them somewhere.

Then it deploys the last version that worked again, with the settings that version had, waits for it,
and ends with exit code 1. If that fails too, it says `GOING BACK ... FAILED TOO` and stops.

> **Going back does not undo database migrations.** The new version may already have changed the
> tables when it started. The old version then runs on the changed tables. That works only if the
> migration kept what the old version uses. If the old version does not work any more, you need a
> fix in a new version, or a database backup from before the deploy.

`make` always ends with 2 when a command fails. For the exit code of the server itself, run
`scripts/stack/deploy.sh staging X.Y.Z`.

## Going back by hand

From your laptop, deploy the older version. This uses your settings of today:

```bash
make deploy-staging VERSION=1.3.0 STAGING_SSH=<ssh target>
```

Or on the server, with the settings that version had. This works for the versions in
`/opt/clingrove/releases`:

```bash
tmux        # so that it goes on if the connection drops
bash /opt/clingrove/releases/1.3.0/scripts/stack/deploy-remote.sh deploy 1.3.0
```

Here too, database migrations are not undone.

## The log

`/var/log/clingrove-deploy.log` on the server has one line per deploy: time (UTC), version, result.

```text
2026-01-10T09:12:44Z 1.3.0 success
2026-01-12T14:03:10Z 1.4.0 failed, went back to 1.3.0
```

A deploy that was refused before it changed anything has no line. The full output of every deploy is
in `/opt/clingrove/runs/<version>-<time>-<number>/output.log`.

## Folders on the server

| Path | What it is |
|---|---|
| `/opt/clingrove/releases/X.Y.Z` | The files of a version and the settings it was deployed with. The last 5 are kept. |
| `/opt/clingrove/env/staging.env` | The settings in use, mode 600. A copy: each deploy writes it again, so change them on the laptop. |
| `/opt/clingrove/current` | The last version that worked. |
| `/opt/clingrove/runs` | The output of each deploy, removed after 30 days. |
| `/opt/clingrove/incoming` | Files just sent, before the checks passed. |

## Common problems

| Message | What to do |
|---|---|
| `the tag ... is not on GitHub` | `git push origin vX.Y.Z`. |
| `stack/env/staging.env is not ready` | The lines above it name the settings. Values are not shown. `SMTP_FROM` may keep its example value, because Mailpit sends nothing. |
| `the tag v... is not in ../clingrove-keycloak` | `git -C ../clingrove-keycloak fetch --tags`. |
| `another deploy is running` | Wait for it. The lock goes away by itself when that deploy ends, also when it is killed. |
| `Docker secrets missing` | [Secrets on a server](secrets.md#stop-cases). |
| `port 80 is used by another program` | Something else on the server has the port: `ss -ltnp`. Caddy needs both ports. |
| `only ... GB free` | Old images stay on the server. Remove those of old versions one by one: `docker image ls`, then `docker image rm <image>`. **Never run a docker prune command: the server also runs another project.** |
| `an image could not be pulled` | `docker login ghcr.io` on the server, with a token that has `read:packages`. |
| `update failed and was rolled back or paused` | The new container of that service did not become healthy. Its log is above the message. |
| `the address in ... answers HTTP 000` | Caddy has no certificate: check DNS and ports 80 and 443 from outside, then `docker service logs clingrove_caddy`. |
| `the address in ... answers HTTP 502` | The gateway or Keycloak does not answer Caddy. |
| `the database check failed` after a change in `db/services.txt`, `db/extensions.txt` or `db/extra-roles.txt` | See below. |
| `stopped before the end` in the log | The deploy was killed or the server restarted. Deploy again. |

**A version that adds a database, role or extension.** Postgres creates them by itself only on an
empty volume. On an existing server the database check of such a version fails and the deploy goes
back. Deploy it by hand once, in its release folder on the server, then deploy it again normally:

```bash
cd /opt/clingrove/releases/X.Y.Z
bash -c 'set -euo pipefail; . scripts/stack/lib.sh; stack_load_env staging
  docker stack deploy --with-registry-auth -c stack/stack.yml -c stack/stack.proxy.yml -c stack/stack.staging.yml clingrove'
bash scripts/stack/db-bootstrap.sh        # when postgres is healthy again
```

New roles need their Docker secrets first: [Secrets on a server](secrets.md).
