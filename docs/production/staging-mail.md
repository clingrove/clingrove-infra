# Emails on staging (Mailpit)

On staging, no email reaches a real person. Mailpit catches every email and shows it on a web
page. Only you can open that page, through an SSH tunnel.

**Contents**

- [What Mailpit does](#what-mailpit-does)
- [Opening it](#opening-it)
- [How the tunnel works](#how-the-tunnel-works)
- [Why it is never public](#why-it-is-never-public)
- [Production needs a real email service](#production-needs-a-real-email-service)
- [Troubleshooting](#troubleshooting)

## What Mailpit does

Keycloak sends the emails: invites, set-password links and password resets. On staging it sends them
to Mailpit (`SMTP_HOST=mailpit`, `SMTP_PORT=1025` in `stack/env/staging.env`). Mailpit keeps them and
sends nothing on, so any made-up address works.

Emails are kept in memory only: a restart or a new deploy of Mailpit can delete them all. If you still need
one, send it again.

`make deploy-staging` deploys it ([Deploying to staging](deploy.md)). By hand: Mailpit comes from
`stack/stack.staging.yml`, the third file of the staging deploy. Load the variables first ([Loading the variables](stack.md#loading-the-variables)):

```bash
docker stack deploy --with-registry-auth -c stack/stack.yml -c stack/stack.proxy.yml \
  -c stack/stack.staging.yml clingrove
```

Never use `stack/stack.local.yml` on a server: it publishes Mailpit's port.

## Opening it

On your laptop, in Git Bash:

```bash
make stack-mail-staging STAGING_SSH=<ssh target>
```

Then open <http://localhost:8025>. Press Ctrl+C to close the tunnel.

- `STAGING_SSH` is what you type after `ssh`: `user@server`, or a name from your `~/.ssh/config`. Do
  not write it in this repo. To avoid typing it, run `export STAGING_SSH=<ssh target>` in your shell.
- That user must be allowed to run `docker` on the server. This is as powerful as root there.
- Use an SSH key: the command connects twice, so a password is asked twice.
- If port 8025 is taken, for example by the local stack, add `MAIL_PORT=8026` and open
  <http://localhost:8026>.

## How the tunnel works

```text
laptop                              staging server
localhost:8025  ==== SSH ====>  sshd ---> Mailpit's address on docker_gwbridge, port 8025
                                           Keycloak ---> mailpit:1025 (network internal)
```

Mailpit is on two networks:

| Network | For |
|---|---|
| `internal` | Keycloak sends emails to `mailpit:1025`. |
| `mail_view` | Only Mailpit is on it. It is not `internal: true`, so Docker also gives Mailpit an address on `docker_gwbridge`, a bridge inside the server. The server can open that address. |

`scripts/stack/mail-staging.sh` asks the server for that address over SSH, then forwards
`localhost:8025` on your laptop to it. The address can change when Mailpit restarts, so it is looked
up every time. Nothing on the server is changed.

## Why it is never public

The emails contain set-password links. Anyone who can read them can take over an account.

- No published port. Docker's published ports bypass the firewall ufw, and Swarm cannot publish on
  127.0.0.1 only.
- No route in Caddy, and not on Caddy's network.
- No password of its own: the SSH login protects it. The other services of the stack can reach it
  on `internal`.

`make stack-check` fails if Mailpit gets a published port, or if another service joins `mail_view`.

## Production needs a real email service

In production, people must receive their emails. Mailpit would swallow them, and nobody could set
a password. So never deploy `stack/stack.staging.yml` to production, and set `SMTP_HOST` in
`stack/env/production.env` to a real email service (not chosen yet, D-05). `make stack-check` fails
if production settings use Mailpit. A service that needs a login also needs `SMTP_AUTH=true`, which
is not finished: see [Environment variables](stack.md#environment-variables).

## Troubleshooting

| Problem | Look at |
|---|---|
| `port 8025 is in use` | A local stack runs on your laptop. Add `MAIL_PORT=8026`. |
| `docker does not work for this user` | The SSH user is not allowed to run `docker` on the server. |
| `no Mailpit container on this server` | Staging was deployed without `stack/stack.staging.yml`, Mailpit is still starting, or it runs on another node: `docker service ps clingrove_mailpit`. |
| The tunnel opens but the page does not load | Mailpit restarted and has a new address: Ctrl+C and run it again. Or the server's sshd forbids tunnels (`AllowTcpForwarding no`). |
| The page is empty | Mailpit restarted, or no email was sent. Check that `SMTP_HOST=mailpit` was loaded for the last deploy, then `docker service logs clingrove_keycloak-config`. |
