# Testing

The tests that check the running stack, and the CI workflow that runs them on GitHub.
Part of the [clingrove-infra docs](../overview.md).

## Pages in this folder

| Page | What's in it |
|---|---|
| [Overview](README.md) (this page) | Every test: what it checks, what it needs, whether CI runs it |
| [The E3 test](e3.md) | The 15 end-to-end checks through the gateway |
| [CI](ci.md) | The seven CI jobs, and running the same checks on your machine |

## On this page

- [All tests](#all-tests)
- [What each stack test checks](#what-each-stack-test-checks)
- [How tests behave](#how-tests-behave)

## All tests

| You type | Script | Needs | Checks | In CI |
|---|---|---|---|---|
| `make test` | the four below | `make up` | Runs `test-db`, `test-keycloak`, `test-keycloak-config`, `test-mailpit` in a row | (each separately) |
| `make test-db` | `tests/db-isolation.sh` | `make up` | Each service's logins reach only their own database, with the right rights | Yes, `db-isolation` |
| `make test-keycloak` | `tests/keycloak-smoke.sh` | `make up` | Keycloak keeps its data in postgres across a restart | Yes, `keycloak-smoke` |
| `make test-keycloak-config` | `tests/keycloak-config.sh` | `make up` | The realm loads, twice in a row, with the right keys and issuer | Yes, `keycloak-config` |
| `make test-mailpit` | `tests/mailpit.sh` | `make up` | Keycloak's emails arrive in Mailpit | No |
| `make test-apps` | `tests/apps-smoke.sh` | `make up-apps` | A real token gets through the gateway to echo-stub | No |
| `make test-e3` | `scripts/test-e3.sh` | `make up-apps` | 15 security checks through the gateway | Yes, `e3-e2e` |

The tests need `bash`, `curl` and `jq`. `make doctor` checks they're installed.

## What each stack test checks

**`test-db`**: see [Database: Testing it](../database/setup.md#testing-it). It logs in
as the service logins themselves, never as the superuser.

**`test-keycloak`**: Keycloak stores its data in postgres, not inside its container.

1. Wait (at most 120 s) until Keycloak is healthy.
2. Get an admin token as `kcadmin`.
3. Create a test realm `smoke-test`, and check it exists.
4. Restart Keycloak, wait until it's healthy, and check `smoke-test` is still there.
5. Delete `smoke-test`. It's also deleted if a step fails.

**`test-keycloak-config`**: loading the realm works and is safe to repeat.

1. Run `make kc-apply` twice; both must succeed.
2. The realm `clingrove` exists.
3. A container on the `internal` network can fetch the realm's signing keys from
   `http://keycloak:8080/…/certs`.
4. Tokens name the issuer `http://127.0.0.1:8180/realms/clingrove`, whichever address
   Keycloak is asked on.

**`test-mailpit`**: Keycloak's emails reach Mailpit.

1. Mailpit's API answers on `http://127.0.0.1:8025`.
2. Delete earlier messages to `doctor.a@dev.local`.
3. Ask Keycloak to send that user a password-reset email.
4. Wait until exactly one message to that user arrives.

**`test-apps`**: the gateway lets a real user through.

1. Get a token for `doctor.a@dev.local` from the dev client `clingrove-dev-cli`.
2. Call `/api/v1/echo/me` through the gateway: expect 200, with organisation A.
3. Check that echo-stub has no published port.

## How tests behave

- **One line per check**, starting with `PASS` or `FAIL`. A `FAIL` line says what was
  wrong.
- **Exit code 1** if any check failed, so CI and scripts can tell.
- **They test the running stack.** Start it first (`make up` or `make up-apps`); they don't
  start or stop it.
- **They never print a password or a token.** Passwords go to `curl` through standard
  input, and tokens through a file only you can read.
