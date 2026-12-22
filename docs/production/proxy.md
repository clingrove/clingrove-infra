# Reverse proxy (Caddy)

In staging and production, Caddy is the only service the internet can reach. It holds the
certificates, answers on ports 80 and 443 and passes requests on to the gateway and Keycloak
(CLG-257). It is an extra stack file, `stack/stack.proxy.yml`, merged over
[`stack.yml`](stack.md). The [local Swarm](local-run.md) runs without it, or with it and test
certificates: [HTTPS run](local-run.md#https-run).

**Contents**

- [What Caddy does](#what-caddy-does)
- [Deploying with the proxy](#deploying-with-the-proxy)
- [Variables](#variables)
- [TLS modes](#tls-modes)
- [What Let's Encrypt needs](#what-lets-encrypt-needs)
- [Where certificates are stored](#where-certificates-are-stored)
- [Who can open the Keycloak admin console](#who-can-open-the-keycloak-admin-console)
- [Visitor addresses and rate limits](#visitor-addresses-and-rate-limits)
- [HSTS](#hsts)
- [Logs](#logs)
- [Troubleshooting](#troubleshooting)

## What Caddy does

| Address | Goes to |
|---|---|
| `https://APP_HOST`, `https://PLATFORM_HOST`, `https://INTAKE_HOST` | `gateway:8080` |
| `https://AUTH_HOST` | `keycloak:8080`, except the [admin paths](#who-can-open-the-keycloak-admin-console) |
| `http://` + one of the four | Redirect (308) to the same address with `https://` |
| `http://` + anything else | 404 |
| `https://` + anything else | No certificate: the TLS connection fails |

- The configuration is `config/caddy/Caddyfile`, a Swarm config with its hash in the name.
- HTTP/1.1 and HTTP/2 only. HTTP/3 is off because only TCP 443 is open.
- No admin API, no secrets, no Docker socket, and only on the network `edge`.
- No body limit and no upstream timeout: the gateway sets both (1 MB, ID card photos 8 MB).
- The healthcheck asks `http://127.0.0.1:2080/healthz`, which listens on the container's
  loopback only. It says that Caddy runs, not that it has certificates.

## Deploying with the proxy

Load the variables as in [Loading the variables](stack.md#loading-the-variables), then give both
files:

```bash
docker compose -f stack/stack.yml -f stack/stack.proxy.yml config -q
docker stack deploy --with-registry-auth -c stack/stack.yml -c stack/stack.proxy.yml clingrove
```

Staging adds a third file after these two, `stack/stack.staging.yml`:
[Emails on staging](staging-mail.md). Never use it in production.

Always give both files. A deploy with `stack.yml` alone leaves Caddy running with its old
settings and puts the gateway's and Keycloak's proxy settings back.

**The subnet of `edge` is fixed when the network is created.** Swarm does not change an existing
network. If the stack already ran without the proxy, or `EDGE_SUBNET` changes, remove the stack
first (`docker stack rm clingrove`; volumes and secrets stay, the site is down meanwhile) and
deploy again. Check it with:

```bash
docker network inspect clingrove_edge --format '{{(index .IPAM.Config 0).Subnet}}'
```

**Several nodes.** Ports 80 and 443 are open on the node where Caddy runs, and its volume is on
that node. Add a placement constraint that keeps Caddy on the node the DNS records point to.

## Variables

From `stack/env/<env>.env`. An empty or missing required variable stops the deploy.

| Variable | Required | Meaning |
|---|---|---|
| `APP_HOST`, `PLATFORM_HOST`, `INTAKE_HOST` | yes | Host names of the three apps, no scheme. The gateway uses the same ones. |
| `AUTH_HOST` | yes | Keycloak's host name. Must be the host of `AUTH_URL`: `render-web-config.sh` stops if they differ. |
| `TLS_MODE` | yes | `internal`, `letsencrypt-staging` or `letsencrypt`, see [TLS modes](#tls-modes). With any other value Caddy does not start. |
| `ACME_EMAIL` | yes | Contact address of the Let's Encrypt account. `internal` ignores it, but it may not be empty. |
| `KEYCLOAK_ADMIN_CIDRS` | yes | Networks that may open the Keycloak admin console. Several: separated by **spaces**, in double quotes (`"192.0.2.0/24 198.51.100.7/32"`). `PLATFORM_ALLOWED_CIDRS` uses commas. |
| `EDGE_SUBNET` | yes | Subnet of the network `edge`, for example `10.90.0.0/24`. Must not overlap a network of the servers. |
| `PLATFORM_TRUSTED_PROXIES` | yes | Same value as `EDGE_SUBNET`. `stack.proxy.yml` sets the gateway's value from `EDGE_SUBNET`, so the two cannot differ once deployed. |
| `CADDY_MEMORY_LIMIT` | no (`128m`) | Memory limit. |

`CONFIG_HASH_CADDYFILE` comes from `scripts/stack/config-hashes.sh`.

## TLS modes

| `TLS_MODE` | Certificates from | Browsers | Use it for |
|---|---|---|---|
| `internal` | Caddy's own test authority | Warn | Trying the proxy without public DNS. |
| `letsencrypt-staging` | Let's Encrypt's test service | Warn | Staging, and the first deploy on a new server: it proves that DNS and ports work. |
| `letsencrypt` | Let's Encrypt | Trust | Production, after `letsencrypt-staging` worked. |

Let's Encrypt limits how many certificates and failed attempts are allowed per week. The test
service has much higher limits, so find DNS and firewall mistakes there. To switch, change
`TLS_MODE` and deploy: Caddy keeps the certificates of each mode apart and gets new ones.

## What Let's Encrypt needs

- **DNS**: a public A record for each of the four host names, pointing to the node that runs
  Caddy. Do not publish AAAA (IPv6) records, see
  [Visitor addresses](#visitor-addresses-and-rate-limits).
- **Ports**: TCP 80 and TCP 443 open from the whole internet. Let's Encrypt checks from
  changing addresses, so an allow-list in the firewall breaks it, now and at every renewal.
- **Outgoing HTTPS** from the node to Let's Encrypt.

Caddy gets the certificates at start and renews them itself.

## Where certificates are stored

In the volume `clingrove_stack_caddy` (`/data` in the container), with the private keys and the
Let's Encrypt account. It survives updates and `docker stack rm`. If it is lost, Caddy requests
everything again, which counts toward the weekly limits: do not delete it to "fix" a problem.
Anyone who can read it can pretend to be the site; treat a backup of it as a secret.

## Who can open the Keycloak admin console

Only visitors whose connection comes from `KEYCLOAK_ADMIN_CIDRS`. For everyone else these paths
on `AUTH_HOST` answer 404, whatever headers they send:

| Path | What it is |
|---|---|
| `/admin`, `/admin/...` | Admin console and admin API |
| `/realms/master`, `/realms/master/...` | The administrators' realm, including their login |

The services are not affected: they call `http://keycloak:8080` inside the cluster.

The [Keycloak reverse proxy guide](https://www.keycloak.org/server/reverseproxy) also says not
to expose `/`, `/metrics` and `/health`. Caddy does not block them:

- `/` only redirects to `/admin/`, which answers 404.
- `/metrics` and `/health` are on Keycloak's port 9000, which Caddy never calls. On port 8080
  they answer 404 (checked with 26.8.2).

## Visitor addresses and rate limits

Caddy sets `X-Forwarded-For`, `-Proto` and `-Host` itself and drops the values a visitor sends,
together with `Forwarded`, `X-Real-IP` and similar headers. `Host` is passed on unchanged.

The gateway (0.1.4 or later, CLG-256) and Keycloak believe these headers only from
`EDGE_SUBNET`. So the platform allow-list and the rate limits work per real visitor, not per
proxy. Whatever runs on `edge` is trusted: put no other service there.

**Known gap: the patient service.** Its own limits on intake sessions and registrations, and the
`ipHash` in its audit entries, use the address that connects to it, which is always the gateway.
So all patients share those limits. The gateway also sends the services Caddy's address in
`X-Forwarded-For`, not the visitor's. Both need a change in those two repos.

**IPv4 only.** Docker passes IPv6 connections to the container through its own bridge address.
Caddy would see all IPv6 visitors as one address: they would share one rate limit and the
allow-lists could not tell them apart. For the same reason, never put Docker ranges in
`KEYCLOAK_ADMIN_CIDRS` or `PLATFORM_ALLOWED_CIDRS`.

## HSTS

HSTS tells browsers to use only HTTPS for an address. Caddy does not add it:

- **Gateway**: sends `max-age=31536000; includeSubDomains` on every response when
  `HSTS_ENABLED=true`.
- **Keycloak**: always sends the same value on its pages (realm default), but not on static
  files or its plain 404s.
- Caddy's own answers (redirects, 404, 502) have no HSTS header.

`includeSubDomains` covers everything below each host name. Do not use a bare domain such as
`example.invalid` as `APP_HOST` unless every name below it has HTTPS.

## Logs

There is no access log, because check-in links contain a secret token. Caddy still logs errors
(for example 502 when the gateway is down); the address and all headers are removed from them.
What is left: visitor IP, host name, method, status and the reason. Do not add a `log` directive
to a site in the Caddyfile. The gateway keeps its own access log.

## Troubleshooting

| Problem | Look at |
|---|---|
| Caddy restarts all the time, or the update rolled back | `docker service logs clingrove_caddy`. `File to import not found: tls_...` means a wrong `TLS_MODE`. |
| No certificate | The same logs, then DNS and ports 80 and 443 from outside. |
| 404 on `/admin` from an admin network | The address Caddy sees may differ (NAT, VPN, IPv6). Compare it with `KEYCLOAK_ADMIN_CIDRS`. |
| All visitors share a rate limit | The subnet of `clingrove_edge` is not `EDGE_SUBNET`, see [Deploying](#deploying-with-the-proxy). |
| 502 | The gateway or Keycloak is down or still starting. |
