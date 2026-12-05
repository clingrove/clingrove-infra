# Identity (Keycloak): Email in dev

Mailpit, which catches Keycloak's emails. Part of [Identity (Keycloak)](README.md) in
the [clingrove-infra docs](../overview.md).

## Email in dev: Mailpit

Keycloak sends emails, for example a password reset. In dev they go to **Mailpit**,
which catches every email instead of delivering it.

| | |
|---|---|
| Web page | <http://127.0.0.1:8025>: every email Keycloak sent |
| How Keycloak reaches it | `mailpit:1025` on the `internal` network, set by `keycloak-config` (`KC_SMTP_HOST`, `KC_SMTP_PORT`) |
| Data | Kept in memory only: lost when Mailpit restarts |
| Test | `make test-mailpit` sends a password-reset email to `doctor.a@dev.local` and waits for it |

Real email delivery will come with hosting.
