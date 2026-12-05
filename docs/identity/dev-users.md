# Identity (Keycloak): Dev users

The test users that exist only in dev. Part of [Identity (Keycloak)](README.md) in the
[clingrove-infra docs](../overview.md).

## Dev users

`realm/dev/10-dev.yaml` adds test users, **only in dev**. All of them share one password,
the value of `secrets/kc_dev_user_password`.

| Organisation A | Organisation B |
|---|---|
| `orgadmin.a@dev.local` | `orgadmin.b@dev.local` |
| `centeradmin.a@dev.local` | `centeradmin.b@dev.local` |
| `doctor.a@dev.local` | `doctor.b@dev.local` |
| `nurse.a@dev.local` | `nurse.b@dev.local` |
| `receptionist.a@dev.local` | `receptionist.b@dev.local` |
| `billing.a@dev.local` | `billing.b@dev.local` |
| `lab.a@dev.local` | `lab.b@dev.local` |

Plus `super.dev`, a Super User. Each user's role matches its name, and each one belongs
to organisation A or B. Two organisations make it possible to test that one can't see
the other's data.
