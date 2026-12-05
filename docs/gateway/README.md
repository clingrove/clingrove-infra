# Gateway and apps

The gateway, the apps behind it, how they're built and started, and how a new app joins
the stack.
Part of the [clingrove-infra docs](../overview.md).

## Pages in this folder

| Page | What's in it |
|---|---|
| [Overview](README.md) (this page) | What the gateway does and its routes |
| [The apps](apps.md) | The apps behind the gateway, and how they're built and started |
| [Adding an app](new-app.md) | The rules a new app follows to join the stack |

## On this page

- [The gateway: the single front door](#the-gateway-the-single-front-door)
- [Routes](#routes)

## The gateway: the single front door

Every request from a browser or tool to a Clingrove app goes through the gateway, on
<http://127.0.0.1:8080>. The apps behind it have no published port.

For each request the gateway:

1. **Checks the token** from Keycloak: signed with Keycloak's keys, issued by
   `http://127.0.0.1:8180/realms/clingrove`, not expired.
2. **Checks the role** the path needs, e.g. `ORG_ADMIN` for the admin API.
3. **Forwards** the request to the right app, adding a correlation ID that shows up in
   every log line of that request.

| | |
|---|---|
| Built from | `../clingrove-api-gateway` (image `clingrove-api-gateway:dev`) |
| Profile | `apps`: started by `make up-apps` |
| Port | `127.0.0.1:8080`, the only published app port |
| Networks | `edge` and `internal` |
| Waits for | Healthy keycloak and echo-stub |
| Settings in `compose.yml` | `KC_ISSUER_URI` (the expected issuer), `KC_JWK_SET_URI` (where to fetch Keycloak's keys: `http://keycloak:8080/…/certs`), `PLATFORM_ALLOWED_CIDRS` (which client addresses may use the platform host) |

The gateway doesn't route to Keycloak. Browsers talk to Keycloak directly on port 8180.

## Routes

The routes live in the gateway repo, in `src/main/resources/application.yml`. In dev:

| Host | Path | Goes to |
|---|---|---|
| any | `/api/v1/echo/**` | `echo-stub` (dev only) |
| `app.localhost` | `/api/v1/admin/**` | `tenant-admin` |
| `platform.localhost` | `/api/v1/platform/**` | `tenant-admin`, only from the addresses in `PLATFORM_ALLOWED_CIDRS` |
| `app.localhost` | everything else | the clinic web app (`web-clinic`) |
| `platform.localhost` | everything else | the platform web app (`web-platform`) |

`*.localhost` names point to your own machine in browsers, so <http://app.localhost:8080>
and <http://platform.localhost:8080> both reach the gateway. The gateway tells the two apps
apart by the name. `web-clinic` and `web-platform` aren't in `compose.yml` yet.
