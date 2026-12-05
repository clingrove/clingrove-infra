# Glossary

The words used in these docs, in plain language, with where to read more. Part of the
[clingrove-infra docs](../overview.md).

**Contents**

- [Docker and Compose](#docker-and-compose)
- [The stack](#the-stack)
- [Login and security](#login-and-security)
- [Data and messages](#data-and-messages)
- [Logs](#logs)

## Docker and Compose

| Word | Meaning | More |
|---|---|---|
| **Image** | A packaged program, ready to run, e.g. `postgres:18.7`. | |
| **Container** | One running copy of an image: like a small separate computer, with its own IP address and its own `127.0.0.1`. | [Services](../services/README.md) |
| **Service** | One entry in `compose.yml`: which image, its settings, ports and secrets. It becomes one container. | [Services](../services/README.md) |
| **Compose** | `docker compose`: starts and stops all the services in `compose.yml` together. | |
| **Project** | The name Compose gives this stack: `clingrove`. Containers, networks and volumes start with it, e.g. `clingrove-postgres-1`. | |
| **Profile** | A group of services that starts only when asked: `observability` or `apps`. Services with no profile always start. | [Overview: Three profiles](../overview.md#three-profiles) |
| **Volume** | Storage that outlives its container, e.g. `clingrove_pgdata` for the database. Deleted only by `make reset`. | [Services](../services/README.md) |
| **Mount** | A file or folder of your machine (or a volume) made visible inside a container. `:ro` means read-only. | |
| **Network** | A private switch Docker creates. Containers plugged into the same one can talk, by name. This stack has `internal` and `edge`. | [Networking: Docker basics](../networking/basics.md) |
| **Published port** | A container's port made reachable from your machine, e.g. `127.0.0.1:5432`. | [Networking: Ports](../networking/README.md#ports-on-your-machine) |
| **Health check** | A small test Docker runs inside a container to tell whether it's ready. `make up` waits until each service is healthy. | |
| **One-shot container** | A container that does one job and exits, e.g. `keycloak-config`. | [Identity: Loading the realm](../identity/realm.md) |
| **Entry point** | The first program a container runs. Some here are wrapper scripts. | [Scripts: Container wrappers](../scripts/wrappers.md) |

## The stack

| Word | Meaning | More |
|---|---|---|
| **make, shortcut, target** | `make <name>` runs a named list of commands from the `Makefile`. These docs call them shortcuts. | [make](../make/README.md) |
| **Sibling repo** | A repo cloned next to this one, e.g. `../clingrove-keycloak`. | [Running: Once per machine](../running/README.md#1-once-per-machine) |
| **Service key** | A service's short name in `db/services.txt`, e.g. `tenant_admin`. Its database, logins and RabbitMQ user are named from it. | [Database](../database/README.md) |
| **Tenant** | One customer organisation. Each sees only its own data. | [Overview](../overview.md#clingrove-and-this-repo) |
| **Gateway** | The single front door to the apps and the API, on port 8080. | [Gateway](../gateway/README.md) |
| **Route** | A gateway rule: requests matching this address and path go to that app. | [Gateway: Routes](../gateway/README.md#routes) |
| **echo-stub** | A test app that answers with what it received. | [Gateway: Apps](../gateway/apps.md) |
| **Dev** | Your machine's stack. Staging and production are set up elsewhere. | |

## Login and security

| Word | Meaning | More |
|---|---|---|
| **Secret** | A password or key, kept in a file in `secrets/`, never in git. | [Secrets](../secrets/README.md) |
| **Manifest** | `secrets.manifest`: the list of every secret's name. | [Secrets](../secrets/README.md) |
| **Keycloak** | The login server: it checks passwords and MFA, and issues tokens. | [Identity: Basics](../identity/basics.md) |
| **Realm** | Keycloak's space for one system's users, roles and clients: here `clingrove`. | [Identity: The realm](../identity/realm.md) |
| **Client** | An app that's allowed to ask Keycloak for tokens, e.g. `clingrove-web`. | [Identity](../identity/README.md) |
| **Role** | What a user may do, e.g. `DOCTOR`. The gateway checks it on every request. | [Identity](../identity/README.md) |
| **Token** | A signed note from Keycloak saying who the user is, their organisation and roles. Sent with each request. | |
| **JWT, claim** | A token's format: header, payload, signature. The payload's facts, e.g. `roles`, are claims. | [Identity: Basics](../identity/basics.md#9-whats-inside-a-token) |
| **Signing keys, JWKS** | Keycloak signs tokens with a private key; services check them with its public keys, the JWKS. | [Identity: Basics](../identity/basics.md#10-how-a-token-is-trusted-signing-keys) |
| **Authorization Code + PKCE** | The safe browser login: the password goes only to Keycloak, and a stolen code is useless. | [Identity: Basics](../identity/basics.md#11-logging-in-from-a-browser) |
| **Session** | Keycloak remembering you after login: idle 30 minutes, at most 10 hours. | [Identity: Basics](../identity/basics.md#13-sessions-and-token-lifetimes) |
| **Issuer** | The address that signed a token: `http://127.0.0.1:8180/realms/clingrove`. | [Networking: One Keycloak, two addresses](../networking/README.md#one-keycloak-two-addresses) |
| **Audience** | Who a token is meant for. The gateway accepts only tokens for `clingrove-api`. | [Testing: E3](../testing/e3.md) |
| **MFA** | A second login step, here a code from an authenticator app (TOTP). | [Identity: Dev users](../identity/dev-users.md) |
| **Dev user** | A test user that exists only in dev, e.g. `doctor.a@dev.local`. | [Identity: Dev users](../identity/dev-users.md) |
| **Super User** | A Clingrove staff member using the platform app. | [Networking: Allow-list](../networking/README.md#the-platform-address-allow-list) |

## Data and messages

| Word | Meaning | More |
|---|---|---|
| **Bootstrap** | `db/bootstrap.sh`: creates the databases and logins. Safe to run again. | [Database: Setup](../database/setup.md) |
| **Login (database)** | A PostgreSQL role that can connect. Each service has three: `_owner`, `_app`, `_platform`. | [Database](../database/README.md) |
| **Superuser** | The `postgres` login, allowed everything. Services never use it. | [Database](../database/README.md) |
| **Migration** | A service's script that creates or changes its tables, run as `_owner`. | |
| **RabbitMQ** | The message broker: services send each other messages through it. | [Messaging: Basics](../messaging/basics.md) |
| **vhost** | RabbitMQ's separate space for this system: `clingrove`. | [Messaging](../messaging/README.md) |
| **Exchange** | RabbitMQ's sorting desk: takes a message and copies it into the matching queues. One per publishing service, e.g. `clingrove.tenant-admin`. | [Messaging: Basics](../messaging/basics.md#5-exchange) |
| **Routing key, binding** | The label on a message, e.g. `user.invite-requested`; and the rule sending matching keys to a queue. | [Messaging: Basics](../messaging/basics.md#6-routing-key-and-binding) |
| **Queue** | A mailbox where messages wait for their consumer. | [Messaging: Basics](../messaging/basics.md#7-queue) |
| **Ack** | The consumer's "done": only then is the message deleted. | [Messaging: Basics](../messaging/basics.md#8-acknowledging-a-message) |
| **Dead-letter queue (DLQ)** | Where a message goes after too many failed tries, for a person to look at. | [Messaging: Basics](../messaging/basics.md#9-when-handling-fails-retry-and-dead-letter-queues) |
| **Definitions file** | `generated/rabbitmq-definitions.json`: RabbitMQ's users and permissions, loaded at every start. | [Messaging: Users](../messaging/users.md) |
| **Idempotent** | Safe to run again: running twice gives the same result as once. | |

## Logs

| Word | Meaning | More |
|---|---|---|
| **Loki, Alloy, Grafana** | Store logs, collect logs, show logs. | [Observability: Basics](../observability/basics.md) |
| **Label** | A tag Loki groups lines by. Only four are allowed. | [Observability: Rules](../observability/rules.md) |
| **Structured metadata** | Searchable values attached to a log line, but not labels, e.g. `correlationId`. | [Observability: Rules](../observability/rules.md) |
| **Stream** | All log lines with the same label values; how Loki stores and finds them. | [Observability: Basics](../observability/basics.md#9-labels-and-streams) |
| **Cardinality** | How many values a label can take. Labels must stay low. | [Observability: Basics](../observability/basics.md#9-labels-and-streams) |
| **LogQL** | Loki's query language: `{labels}`, then filters. | [Observability: Basics](../observability/basics.md#12-logql-asking-loki) |
| **Retention** | How long logs are kept: 7 days. | [Observability: Basics](../observability/basics.md#14-retention) |
| **Correlation ID** | An ID the gateway gives each request, logged by every service that handles it. | [Observability: Reading logs](../observability/reading-logs.md) |
| **PHI** | Personal health information: patient data. Never in logs. | [Observability: Rules](../observability/rules.md#no-patient-data-in-logs) |
