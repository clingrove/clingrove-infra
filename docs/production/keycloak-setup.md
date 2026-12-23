# Keycloak setup after a deploy

On staging, `make deploy-staging` does step 1 by itself ([Deploying to staging](deploy.md)). Step 2 is
always by hand.

A deploy starts Keycloak and imports the realm. Two things are still missing, and each has a
script (CLG-267):

1. **Permissions**: tenant-admin may not manage users yet, so inviting an Org Admin fails.
2. **The first Super User**: the realm has no users, so nobody can log in to the platform app.

Both scripts run on the server and reach Keycloak from inside. The admin pages stay closed to the
internet: `KEYCLOAK_ADMIN_CIDRS` does not change ([Reverse proxy](proxy.md#who-can-open-the-keycloak-admin-console)).

**Contents**

- [Before you start](#before-you-start)
- [Step 1: permissions](#step-1-permissions)
- [Step 2: a Super User](#step-2-a-super-user)
- [What the new Super User does](#what-the-new-super-user-does)
- [Sending the link again](#sending-the-link-again)
- [How it works](#how-it-works)
- [Troubleshooting](#troubleshooting)

## Before you start

- You are logged in on a Swarm manager, in the folder of this repo, and the stack is deployed.
- `jq` is installed (`apt install jq`). `make` is optional: each step shows both ways.
- The server can download an image from `mcr.microsoft.com` (once, about 150 MB).
- The file `scripts/apply-admin-permissions.sh` of clingrove-keycloak is on the server. Take it from
  the version in `KEYCLOAK_CONFIG_IMAGE` (`deploy/images.env`): clone that repo next to this one,
  or copy the one file. It holds no secret.
- Emails work: on staging Mailpit catches them ([Emails on staging](staging-mail.md)). Production
  needs a real email service first.

## Step 1: permissions

```bash
bash scripts/stack/keycloak-permissions.sh ../clingrove-keycloak/scripts/apply-admin-permissions.sh
# or, with clingrove-keycloak next to this repo:
make stack-keycloak-permissions
```

It waits until Keycloak is healthy and the realm import (`keycloak-config`) has completed, then
prints one line per permission: `created`, `updated` or `unchanged`. The last line says `PASS`.

After this, tenant-admin may manage users and give them the roles ORG_ADMIN, DOCTOR and
RECEPTIONIST. It can never give SUPER_USER.

Run it after the first deploy, and after a deploy with a new clingrove-keycloak version. Running it
again is safe: what is already right is not changed.

## Step 2: a Super User

```bash
bash scripts/stack/create-super-user.sh <email> "<first name>" "<last name>"
# or
make stack-super-user SU_EMAIL=<email> SU_FIRST="<first name>" SU_LAST="<last name>"
```

It shows the server and the environment and asks you to type the environment name (for example
`staging`). Anything else stops it, and nothing is changed.

Then it creates the user with the role SUPER_USER, without an organisation and without a password,
and Keycloak emails a link. You never see or choose the password.

If the user exists already, nothing is changed. The script says whether the setup is finished.

## What the new Super User does

The link works for 72 hours. Have an authenticator app ready on a phone.

1. Open the link in the email. The address starts with `AUTH_URL`.
2. Confirm, then choose a password of at least 12 characters. It may not be the email address.
3. Scan the QR code with the authenticator app and type the 6-digit code.
4. Open the platform app and log in with the email, the password and a new code.

The email and the pages are in Arabic first (the realm's default language); the login page has a
language menu.

## Sending the link again

For a link that expired or got lost, before the setup was finished:

```bash
bash scripts/stack/create-super-user.sh --resend <email>
# or
make stack-super-user SU_EMAIL=<email> SU_RESEND=1
```

The new link asks only for what is still missing. Nothing is sent when the setup is finished, when
the user does not exist, or when the user is not a working Super User.

## How it works

- A script runs once in a small Swarm service, `clingrove-kc-permissions` or
  `clingrove-kc-super-user`, on the network `internal`. There `http://keycloak:8080` answers.
- The service has no port and no restart. It is removed on every exit, also after an error, Ctrl+C or
  a lost SSH connection, together with its temporary Swarm config and secret.
- The `kcadmin` password is the Docker secret that `keycloak-config` uses, mounted as a file. It is
  never an argument, a variable or output. The name and email travel as a temporary secret.
- The image is Microsoft's `azure-cli`, pinned by digest (`KC_JOB_IMAGE` in `scripts/stack/lib.sh`).
  Only its bash, curl and jq are used: no image of the stack has all three.

| Setting | Default | Meaning |
|---|---|---|
| `KC_WAIT_SECONDS` | `600` | How long to wait for Keycloak and `keycloak-config` |
| `KC_JOB_SECONDS` | `600` | How long the service may take, with the download of its image |

## Troubleshooting

| Message | What to do |
|---|---|
| `keycloak-config failed` | The realm import failed; its last log lines are above the message. Fix that, then `docker service update --force clingrove_keycloak-config`. |
| `Keycloak refused the login of kcadmin`, `admin token request returned HTTP 401` | The Docker secret does not hold the current password. See [Changing kc_admin](secrets.md#kc_admin). |
| `THE EMAIL WAS NOT SENT` | The user exists, the email does not. Check `SMTP_HOST` and the other `SMTP_` settings and `docker service logs clingrove_keycloak`, then [send the link again](#sending-the-link-again). |
| `PASS`, but no email arrives | The mail server accepted it. Look in the spam folder and in the mail server's own log. |
| `this user is not a working Super User` | The email belongs to somebody else's login, or the user was disabled. The script never changes it: use the admin console or another email. |
| `the service clingrove-kc-... exists` | Another run is busy. If not, one was killed: run the `docker service rm` of the message. |
| `the job failed: Rejected` or `No such image` | The server cannot download from `mcr.microsoft.com`. |
