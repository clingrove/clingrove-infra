# Identity (Keycloak)

How people and services log in: Keycloak, the realm it's loaded with, the dev test
users, and Mailpit for email.
Part of the [clingrove-infra docs](../overview.md).

New to Keycloak? Read [Basics](basics.md) first.

## Pages in this folder

| Page | What's in it |
|---|---|
| [Basics](basics.md) | From zero: realm, user, role, client, token and its claims, signing keys, browser login with PKCE, sessions, MFA |
| [Overview](README.md) (this page) | What Keycloak does, its container, and what's in the realm |
| [Loading the realm](realm.md) | How `make kc-apply` loads the realm into Keycloak |
| [Dev users](dev-users.md) | The test users that exist only in dev |
| [Email in dev](mailpit.md) | Mailpit, which catches Keycloak's emails |

## On this page

- [What Keycloak does here](#what-keycloak-does-here)
- [The keycloak container](#the-keycloak-container)
- [What's in the realm](#whats-in-the-realm)

## What Keycloak does here

Keycloak is the **login server**. A person logs in to Keycloak, not to the app. Keycloak
then gives the app a **token**: a signed note saying who the person is, which
organisation they belong to, and which roles they have. The gateway checks that token on
every request.

```text
browser ──log in──▶ keycloak ──token──▶ browser ──request + token──▶ gateway ──▶ service
```

## The keycloak container

| | |
|---|---|
| Image | `quay.io/keycloak/keycloak:26.8.2`, in **dev mode** (plain HTTP, no TLS) |
| Address from your machine | <http://127.0.0.1:8180>: login pages and the admin console |
| Address from other containers | `http://keycloak:8080` on the `internal` network, used to fetch the signing keys |
| Token issuer | `http://127.0.0.1:8180/realms/clingrove`: every token says it came from here, and the services check that |
| Data | The `keycloak` database in postgres (login `keycloak`, password `secrets/db_keycloak`) |
| Admin user | `kcadmin`, password in `secrets/kc_admin` |
| Waits for | A healthy postgres |
| Started by | `make up`, `make up-obs`, `make up-apps` |

Keycloak can't read passwords from files by itself, so it starts through a small
wrapper, `config/keycloak/entrypoint.sh`. The wrapper reads `db_keycloak` and `kc_admin`
from `/run/secrets/` and passes them to Keycloak without printing them.

Keycloak isn't behind the gateway. Your browser talks to it directly on port 8180.

## What's in the realm

A short map of the realm files in `../clingrove-keycloak/realm`. That repo's README has
the full details.

**Clients**: the apps allowed to ask Keycloak for tokens.

| Client | Used by | Kind |
|---|---|---|
| `clingrove-web` | The clinic web app in the browser | Public, browser login (Authorization Code + PKCE) |
| `clingrove-platform` | The platform app, for Super Users only | Public, browser login with its own login flow |
| `clingrove-tenant-admin` | The tenant-admin service itself | Confidential: logs in with `kc_tenant_admin_client_secret` |
| `clingrove-mfa` | Holds the `MFA_REQUIRED` role; nobody logs in with it | Helper |
| `clingrove-dev-cli`, `clingrove-dev-noaud` | Tests and tools such as curl or Postman (**dev only**) | Public, user name + password login |

**Roles**: what a person may do. `ORG_ADMIN`, `CENTER_ADMIN`, `DOCTOR`, `NURSE`,
`RECEPTIONIST`, `BILLING_CLERK`, `LAB` and `SUPER_USER`. The gateway and services check
them. A user with `MFA_REQUIRED` must also pass a one-time code (TOTP) when logging in.
