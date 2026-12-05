# Identity (Keycloak): Loading the realm

How `make kc-apply` loads the realm into Keycloak. Part of [Identity
(Keycloak)](README.md) in the [clingrove-infra docs](../overview.md).

## The realm

Keycloak starts empty: no realm, no clients, no users. The **realm** is the Clingrove
login setup: its clients (the apps that may ask for tokens), roles, login flows and, in
dev, test users. Its files live in the sibling repo `../clingrove-keycloak/realm`.
`kc-apply` loads them into Keycloak.

```mermaid
sequenceDiagram
  autonumber
  participant M as make
  participant KC as keycloak-config
  participant RF as clingrove-keycloak/realm
  participant K as keycloak

  M->>KC: kc-apply: run the one-shot container
  activate KC
  Note right of KC: runs config/keycloak-config/entrypoint.sh
  KC->>KC: read kc_admin, kc_tenant_admin_client_secret, kc_dev_user_password
  KC->>RF: read base/*.yaml, then dev/*.yaml (dev only)
  KC->>K: log in as kcadmin, apply what changed
  KC-->>M: done, container exits
  deactivate KC
```

**What runs.** `make kc-apply` runs `docker compose run --rm keycloak-config`: it starts
the container, waits for it to finish, then removes it. `make up` and `make up-obs`
call it at the end, once Keycloak is healthy.

**What it reads** (arrows 2–3):

| Input | Used for |
|---|---|
| Secret `kc_admin` | Logging in to Keycloak as the admin `kcadmin` |
| Secret `kc_tenant_admin_client_secret` | The client secret of the tenant-admin client. tenant-admin gets the same secret, so they match. |
| Secret `kc_dev_user_password` | The password of the dev test users, e.g. `doctor.a@dev.local` (dev only) |
| `realm/base/*.yaml` | Always: realm, user profile, client scopes, clients, roles, login flows |
| `realm/dev/*.yaml` | Only when `CLINGROVE_ENV=dev` (the default): test users and dev clients |

Files are applied in name order: `00-realm.yaml`, then `10-…`, and so on.

**Safe to repeat** (arrow 4). It compares the files with what's already in Keycloak and
applies only the differences. Users that aren't in the files are never changed or
deleted, so accounts you create by hand survive.

**Run it yourself** after pulling new realm files in `clingrove-keycloak`:
`make kc-apply`. Keycloak must already be running.
