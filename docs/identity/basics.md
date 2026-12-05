# Identity (Keycloak): Basics

What a login server is and every Keycloak word you'll meet, from zero, with this
stack's real realm as the example. Read this first if the rest of
[Identity](README.md) is confusing. Part of the [clingrove-infra docs](../overview.md).

**Contents**

- [1. Why a login server](#1-why-a-login-server)
- [2. Who are you, and what may you do](#2-who-are-you-and-what-may-you-do)
- [3. The words, on one picture](#3-the-words-on-one-picture)
- [4. Realm](#4-realm)
- [5. User and attributes](#5-user-and-attributes)
- [6. Role](#6-role)
- [7. Client](#7-client)
- [8. Token](#8-token)
- [9. What's inside a token](#9-whats-inside-a-token)
- [10. How a token is trusted: signing keys](#10-how-a-token-is-trusted-signing-keys)
- [11. Logging in from a browser](#11-logging-in-from-a-browser)
- [12. Other ways to get a token](#12-other-ways-to-get-a-token)
- [13. Sessions and token lifetimes](#13-sessions-and-token-lifetimes)
- [14. MFA](#14-mfa)
- [15. Login protections](#15-login-protections)
- [16. Realm as code](#16-realm-as-code)
- [17. See it yourself](#17-see-it-yourself)

## 1. Why a login server

Without one, every service would keep its own passwords, its own login page and its own
idea of who's allowed in. With one, **only Keycloak ever sees a password**:

```text
without:  browser ─password─▶ tenant-admin      browser ─password─▶ patient      …
with:     browser ─password─▶ keycloak ─token─▶ browser ─token─▶ any service
```

A person logs in **once, to Keycloak**. Keycloak gives back a **token**, a signed pass.
The browser shows the token with every request, and services trust the pass instead of
asking for a password. Like a hotel: you show your ID once at reception, then your key
card opens your room.

Keycloak follows two standards, so any library can work with it:

- **OAuth 2.0**: how an app gets a token.
- **OpenID Connect (OIDC)**: OAuth 2.0 plus who the user is.

## 2. Who are you, and what may you do

Two different questions, often mixed up:

| Word | Question | Answered by |
|---|---|---|
| **Authentication** (authn) | *Who are you?* Password, MFA code | Keycloak, at login |
| **Authorisation** (authz) | *What may you do?* May a receptionist open this page? | The gateway and services, on every request, from the roles in the token |

Keycloak proves who you are and writes your roles into the token. It doesn't decide
what a role may do: that's in the gateway's routes and the services' code.

## 3. The words, on one picture

```mermaid
flowchart TB
  subgraph KC["Keycloak"]
    subgraph M["realm: master"]
      admin["user kcadmin<br/>(runs Keycloak)"]
    end
    subgraph R["realm: clingrove"]
      U["Users<br/>doctor.a@dev.local …<br/>+ attributes org_id, center_ids"]
      RO["Roles<br/>DOCTOR, NURSE, …"]
      CL["Clients<br/>clingrove-web, clingrove-platform, …"]
      SC["Client scopes<br/>clingrove-api: what goes in the token"]
      FL["Login flows<br/>password, then MFA if needed"]
    end
  end
  U -->|"has"| RO
  CL -->|"uses"| SC
  CL -->|"logs users in with"| FL
  CL -->|"1 · receives a token for a user"| T(["Token<br/>who · org · roles · for clingrove-api"])
```

- A **realm** holds everything below it.
- **Users** have **roles** and **attributes**.
- A **client** is an app allowed to ask for tokens. It logs users in with a **login flow**,
  and its **client scopes** decide what's written in the token it gets.

The sections below explain each word.

## 4. Realm

A **realm** is a separate world inside Keycloak, with its own users, roles, clients and
settings. Users of one realm don't exist in another.

| Realm | What it's for |
|---|---|
| `master` | Keycloak's own: holds the admin `kcadmin`, who manages Keycloak. Never used by apps. |
| `clingrove` | Everything Clingrove: its users, roles and clients |

Every Keycloak address names its realm, e.g.
`http://127.0.0.1:8180/realms/clingrove/…`.

## 5. User and attributes

A **user** is a person who can log in: an email (used as the user name), a password, and
extra fields called **attributes**. Clingrove's users have:

| Attribute | Meaning | Example |
|---|---|---|
| `org_id` | The organisation (tenant) the user belongs to | Organisation A's ID |
| `center_ids` | The centres within it they work at; can be several | `["…", "…"]` |
| `locale` | Their language | `en` |

Users can't change `org_id` or `center_ids` themselves: only an admin can. Otherwise a
user could move into another organisation.

Users aren't created by signing up (sign-up is off). In dev they come from the realm
files ([Dev users](dev-users.md)); for real organisations, tenant-admin creates them.

## 6. Role

A **role** is a name for a job, and what it's allowed to do follows from it:
`ORG_ADMIN`, `CENTER_ADMIN`, `DOCTOR`, `NURSE`, `RECEPTIONIST`, `BILLING_CLERK`, `LAB`,
`SUPER_USER`.

| Kind | Belongs to | Here |
|---|---|---|
| **Realm role** | The whole realm | All the job roles above |
| **Client role** | One client | `MFA_REQUIRED`, on the helper client `clingrove-mfa` |

`MFA_REQUIRED` isn't a job: it's a flag meaning *"this user must use MFA"* (see
[section 14](#14-mfa)). It's a client role so it never appears in the token's list of
roles.

## 7. Client

A **client** is an **app** that's allowed to ask Keycloak for tokens. Not a person: an
app. Each has an ID, e.g. `clingrove-web`.

| Kind | Meaning | Here |
|---|---|---|
| **Public client** | Runs where it can't keep a secret, like a browser. Proves itself by where it sends the user back to. | `clingrove-web`, `clingrove-platform`, the dev clients |
| **Confidential client** | Runs on a server, so it can hold a **client secret**, a password for the app | `clingrove-tenant-admin`, secret in `secrets/kc_tenant_admin_client_secret` |

Words on a client's settings page:

| Word | Meaning |
|---|---|
| **Redirect URI** | Where Keycloak may send the browser back after login. `clingrove-web`: only `http://app.localhost:8080/*`. A login asking to go anywhere else is refused, so a fake site can't receive a token. |
| **Web origin** | Which web page may call Keycloak from the browser (CORS) |
| **Service account** | Lets a confidential client get a token **for itself**, with no user. tenant-admin uses it to call Keycloak's admin API, e.g. to create users. |
| **Client scope** | A reusable set of things to put in the token. `clingrove-api` adds the audience and the `org_id`, `center_ids` and `locale` claims. |
| **Protocol mapper** | One rule inside a scope: *copy the user's attribute `org_id` into the token as `org_id`* |

## 8. Token

A **token** is the signed pass. There are three kinds:

| Token | For | Lifetime here |
|---|---|---|
| **Access token** | Sent with every request to the API; the one the gateway checks | **5 minutes** |
| **Refresh token** | Sent only to Keycloak, to get a new access token without logging in again | Until the session ends; each one works **once** |
| **ID token** | Tells the app who logged in, for showing their name | Like the access token |

The access token travels in a header:

```text
Authorization: Bearer eyJhbGciOiJSUzI1NiIs…
```

**Bearer** means *whoever holds it may use it*, like cash. That's why tokens are short
lived, never logged, and never put in a URL.

## 9. What's inside a token

A token is a **JWT** (JSON Web Token, said "jot"): three parts joined by dots.

```text
eyJhbGciOi…  .  eyJpc3MiOi…  .  SflKxwRJSM…
   header          payload        signature
```

The first two are just JSON in base64: anyone can read them. The third is the
signature (next section). The payload holds **claims**, facts about the user. For
`doctor.a@dev.local`, worked out from the realm files:

```json
{
  "iss": "http://127.0.0.1:8180/realms/clingrove",
  "aud": "clingrove-api",
  "sub": "<the user's ID>",
  "azp": "clingrove-web",
  "exp": 1765000300,
  "org_id": "<organisation A's ID>",
  "center_ids": ["<centre ID>"],
  "locale": "en",
  "roles": ["DOCTOR"]
}
```

| Claim | Meaning | The gateway checks |
|---|---|---|
| `iss` (issuer) | Who made the token | Must be exactly `http://127.0.0.1:8180/realms/clingrove` |
| `aud` (audience) | Who the token is for | Must include `clingrove-api`. A token for another app is refused, even if valid. |
| `sub` (subject) | The user's ID in Keycloak | |
| `azp` | Which client asked for it | |
| `exp` (expiry) | When it stops working, in seconds since 1970 | Must be in the future |
| `org_id`, `center_ids` | The user's organisation and centres | Passed to services, so each only sees its own tenant's data |
| `roles` | The user's job roles | Matched against the route's allowed roles |

The gateway **removes** any `X-Clingrove-Org-Id` header a caller sends, and sets the
organisation only from the token. So nobody can claim another organisation by sending a
header.

## 10. How a token is trusted: signing keys

Anyone can read a token, so what stops someone writing their own with
`"roles": ["SUPER_USER"]`? The **signature**.

- Keycloak has a **private key**, which never leaves it. It signs each token with it.
- It publishes the matching **public key**. The public key can check a signature but
  can't make one.

```mermaid
sequenceDiagram
  autonumber
  participant KC as Keycloak
  participant GW as gateway
  participant B as Browser

  GW->>KC: GET keycloak:8080/realms/clingrove/protocol/openid-connect/certs
  KC-->>GW: public keys (JWKS)
  Note over GW: keeps them in memory
  B->>GW: request + token
  GW->>GW: check signature with the public key, then iss, aud, exp, roles
  GW-->>B: 401 if any check fails
```

1. **The gateway fetches the public keys** once, from the `certs` address. The list of
   keys is called a **JWKS** (JSON Web Key Set).
2. **Keycloak answers** with them. They aren't secret.
3. **The gateway keeps them**, so it doesn't call Keycloak on every request.
4. **A request arrives** with a token.
5. **The gateway checks** that the signature matches (the token wasn't changed or
   forged), then the issuer, audience, expiry and roles.
6. **Any failure** is refused: 401 for a bad token, 403 for a missing role.

So the gateway trusts a token **without asking Keycloak each time**. Why the gateway
fetches keys at `keycloak:8080` but checks the issuer `127.0.0.1:8180`:
[One Keycloak, two addresses](../networking/README.md#one-keycloak-two-addresses).

## 11. Logging in from a browser

The clinic app uses the **Authorization Code flow with PKCE**, the safe way for apps in
a browser. The password is typed only on Keycloak's page, never in the app.

```mermaid
sequenceDiagram
  autonumber
  actor U as Person
  participant A as Clinic app (browser)
  participant KC as Keycloak :8180
  participant GW as gateway :8080

  U->>A: open app.localhost:8080
  A->>A: make a random secret, keep it; send only its hash
  A->>KC: redirect to the login page (client clingrove-web, hash)
  U->>KC: email + password (+ MFA code)
  KC->>A: redirect back to app.localhost:8080 with a one-time code
  A->>KC: code + the original secret
  KC->>KC: secret matches the hash?
  KC-->>A: access token + refresh token + ID token
  A->>GW: API request + access token
```

1. **The person opens the app.**
2. **The app makes a random secret** (the *code verifier*) and keeps it. It will send
   only its hash (the *code challenge*) first. This is **PKCE**, said "pixie".
3. **The app sends the browser to Keycloak's login page**, naming its client and the
   hash.
4. **The person logs in on Keycloak's page.** The app never sees the password.
5. **Keycloak sends the browser back** to the app's redirect URI, with a short-lived
   one-time **authorisation code**. Not a token yet.
6. **The app swaps the code for tokens**, and sends the original secret with it.
7. **Keycloak checks** that the secret matches the hash from step 3. If someone stole
   the code on the way, they don't have the secret, and get nothing.
8. **Keycloak returns the tokens.**
9. **The app calls the API** with the access token.

When the access token expires after 5 minutes, the app uses the refresh token to get a
new one, without asking the person again.

## 12. Other ways to get a token

| Way (grant) | Who | Here |
|---|---|---|
| **Authorization Code + PKCE** | People, in a browser | `clingrove-web`, `clingrove-platform` |
| **Client credentials** | A service, for itself, with its client secret | tenant-admin, through its service account |
| **Password grant** (direct access) | A script sends the user name and password straight to Keycloak | **Dev only**: `clingrove-dev-cli` and `clingrove-dev-noaud`, for tests and curl. Turned off on the real clients. |
| **Refresh token** | An app, renewing an access token | All the browser apps |

`clingrove-dev-noaud` exists to test one thing: its tokens lack the `clingrove-api`
audience, so the gateway must refuse them.

## 13. Sessions and token lifetimes

Logging in also opens a **session** in Keycloak: it remembers you, with a cookie, so
you're not asked again for a while.

| Setting | Value | Meaning |
|---|---|---|
| Access token lifespan | 5 minutes | A stolen access token is useless soon |
| Session idle | 30 minutes | No activity for 30 minutes: logged out |
| Session max | 10 hours | Logged out after 10 hours, active or not |
| Refresh token reuse | 0 | Each refresh token works once. Using an old one again is refused, which exposes a stolen copy. |

**Logout** ends the session in Keycloak; the app then drops its tokens.

## 14. MFA

**MFA** (multi-factor authentication) asks for a second proof after the password: a
6-digit code from an authenticator app on the phone, such as Google Authenticator. The
code changes every 30 seconds. This kind of code is called **TOTP** (time-based one-time
password).

The **login flow** (`clingrove-browser`) decides when to ask:

```mermaid
flowchart TD
  A["email + password"] --> B{"user has<br/>MFA_REQUIRED?"}
  B -->|yes| C["ask for the code<br/>(set it up first if missing)"]
  B -->|no| D{"user set up<br/>TOTP anyway?"}
  D -->|yes| C
  D -->|no| E(["logged in"])
  C --> E
```

- **Users with `MFA_REQUIRED`** must enter a code. The first time, Keycloak shows a QR
  code to scan, the *required action* **Configure OTP**.
- **Other users** are asked only if they chose to set it up.

A **required action** is something Keycloak makes a user do at their next login: set up
TOTP, set a new password, verify their email.

## 15. Login protections

| Protection | Setting |
|---|---|
| **Brute-force lockout** | After 5 wrong passwords the account is locked for a while; the wait grows by 60 s each time, up to 15 minutes |
| **Password policy** | At least 12 characters, not the user name, not the email |
| **No sign-up** | Users can't create their own account |

## 16. Realm as code

Everything above, realm settings, clients, roles, scopes, flows and dev users, is
written in **YAML files** in `../clingrove-keycloak/realm/`, not clicked together in the
admin console:

| Folder | Loaded | Holds |
|---|---|---|
| `base/` | Always | Realm settings, user profile, scopes, clients, roles, flows |
| `dev/` | Only in dev | The dev clients and dev users |

**keycloak-config-cli** reads the files and makes Keycloak match them, each time
`make kc-apply` runs. A change made by hand in the admin console, to anything the files
define, is undone at the next run. Change the files instead. See [Loading the realm](realm.md).

Keycloak itself stores the result in its own database in postgres. **Dev mode**
(`start-dev`) means plain HTTP and relaxed checks: for your machine only.

## 17. See it yourself

**The realm's public settings**, with the issuer and every address:

```text
curl http://127.0.0.1:8180/realms/clingrove/.well-known/openid-configuration
```

**The public keys** the gateway fetches:

```text
curl http://127.0.0.1:8180/realms/clingrove/protocol/openid-connect/certs
```

**The admin console**: <http://127.0.0.1:8180>, user `kcadmin`, password in
`secrets/kc_admin`. Switch from `master` to `clingrove` at the top left, then look at
**Clients**, **Realm roles**, **Users** (open one, then **Attributes** and **Role
mapping**) and **Authentication**. Look, but change things in the realm files.

**Read a token.** A token is only base64, so <https://jwt.io> or any JWT decoder shows its
claims. Use dev tokens only: a real token pasted into a website is a token given away.
