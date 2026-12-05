# Testing: CI

The GitHub workflow that checks every pull request, and how to run the same checks on
your machine. Part of [Testing](README.md) in the [clingrove-infra docs](../overview.md).

**Contents**

- [When it runs](#when-it-runs)
- [The seven jobs](#the-seven-jobs)
- [Repo secrets CI needs](#repo-secrets-ci-needs)
- [Running the checks on your machine](#running-the-checks-on-your-machine)

## When it runs

`.github/workflows/ci.yml` runs on **every pull request**, and on every push to `main`.
All seven jobs should be **required checks** on `main`, so a pull request can't be merged
until they all pass.

Each job starts on a clean GitHub machine, makes **throwaway secrets** with `make init`,
and deletes its containers and volumes at the end (`docker compose down -v`), even when it
fails. When a test fails, the job prints the last 200 log lines of the containers it
started.

## The seven jobs

| Job | What it does | Fails when |
|---|---|---|
| `compose` | `make init`, then `docker compose config -q` | `compose.yml` isn't valid |
| `lint` | `make lint`: yamllint on `compose.yml`, `.github/` and `config/` | A YAML file breaks the rules in `.yamllint` |
| `secrets` | gitleaks on the **whole git history**, with `.gitleaks.toml` | Something that looks like a password or key was ever committed |
| `db-isolation` | Starts postgres, runs `make test-db` | A database login can reach what it shouldn't |
| `keycloak-smoke` | Starts postgres and Keycloak, runs `make test-keycloak` | Keycloak loses its data on restart |
| `keycloak-config` | Checks out `clingrove-keycloak` next to this repo, starts postgres and Keycloak, runs `make test-keycloak-config` | The realm doesn't load, or doesn't load twice |
| `e3-e2e` | Checks out `clingrove-keycloak` and `clingrove-api-gateway`, builds the gateway with Java 21, runs `make up-apps` and `make test-e3` | Any of the [15 E3 checks](e3.md) fails |

**Two CI-only differences:**

- Secret files are made readable by everyone (`chmod -R a+rX secrets`), and so is the
  RabbitMQ users file (`RABBITMQ_DEFINITIONS_MODE=644`), because there the containers run
  as other users. They're throwaway values, so that's safe.
- `e3-e2e` starts only the gateway and echo-stub (`APPS_SERVICES="gateway echo-stub"`):
  tenant-admin isn't checked out there.

## Repo secrets CI needs

Set in GitHub, under the repo's or organisation's **Settings → Secrets**:

| Secret | Used by | What it is |
|---|---|---|
| `CLINGROVE_KEYCLOAK_TOKEN` | `keycloak-config`, `e3-e2e` | A token that can read `clingrove-keycloak` |
| `CLINGROVE_GATEWAY_TOKEN` | `e3-e2e` | A fine-grained token with **Contents: read** on `clingrove-api-gateway` |
| `GPR_READ_USER`, `GPR_READ_TOKEN` | `e3-e2e` | A GitHub user and a classic token with **read:packages**, so the gateway build can fetch Clingrove's libraries |

If `GPR_READ_USER` or `GPR_READ_TOKEN` is missing, `e3-e2e` stops at once with an error
naming them.

## Running the checks on your machine

| You type | Same as job |
|---|---|
| `make ci` | `compose`, `lint` and `secrets` together: `make init`, `make config`, `make lint`, `make gitleaks` |
| `make test-db` | `db-isolation` |
| `make test-keycloak` | `keycloak-smoke` |
| `make test-keycloak-config` | `keycloak-config` |
| `make test-e3` | `e3-e2e` (after `make up-apps`) |

`make lint` needs yamllint. On Windows, if it isn't installed, `uvx yamllint` runs it
without installing. `make gitleaks` is skipped, with a message, if gitleaks isn't installed.

Unlike CI, these run on **your** stack and secrets, and leave it running. To test from
scratch like CI does, run `make reset` first.
