# E3 demo: real login and MFA (CLG-109)

A person logs in through the real browser client `clingrove-web` (Authorization Code + PKCE
S256) in Postman or Insomnia, passes TOTP when the user has `MFA_REQUIRED`, and calls the
gateway with the access token. `clingrove-dev-cli` (password grant) is **not** used here
(G4); it is only for `make test-e3`. MFA is asked only for users with the helper client role
`clingrove-mfa.MFA_REQUIRED`, which comes with `ORG_ADMIN`, `CENTER_ADMIN` and `DOCTOR` (K5).

Do not record screenshots, tokens, authorization codes, TOTP secrets or QR codes in this file.

## Run record

- **Date:** _YYYY-MM-DD HH:MM UTC_
- **OS / tools:** _e.g. Windows 11, Git Bash, Docker x.y, Compose x.y, Postman x.y (or Insomnia x.y)_
- **Commit:** _`clingrove-infra` sha, `clingrove-keycloak` sha, `clingrove-api-gateway` sha_
- **Image tags:** `quay.io/keycloak/keycloak:26.8.2`, `adorsys/keycloak-config-cli:6.6.0-26.8.1`,
  `axllent/mailpit:v1.34.0`, `postgres:18.7`, `clingrove-api-gateway:dev`,
  `clingrove-echo-stub:dev` _(correct if `compose.yml` changed)_
- **Result:** _all steps PASS / n FAIL_

## Before you start

1. `clingrove-keycloak` and `clingrove-api-gateway` are cloned next to this repo.
2. Start from a fresh stack so `doctor.a` has no TOTP yet:

   ```sh
   RESET_CONFIRM=yes make reset    # DESTRUCTIVE: deletes the stack volumes
   make init && make up-apps       # postgres, rabbitmq, keycloak, mailpit, realm, gateway, echo-stub
   make test-e3                    # optional sanity check, must end with "all 15 checks PASSED"
   ```

3. The dev users' password is in `secrets/kc_dev_user_password`. Type or paste it into the
   Keycloak login page only; do not save it in Postman/Insomnia or in this file.
4. Have an authenticator app ready (Google Authenticator, Aegis, FreeOTP, 1Password, ...).

## Settings (Postman / Insomnia)

Create one request `GET http://127.0.0.1:8080/api/v1/echo/me` and set its auth to
**OAuth 2.0** (Postman: *Authorization* tab; Insomnia: *Auth* → *OAuth 2.0*):

| Setting | Value |
|---------|-------|
| Grant type | Authorization Code (With PKCE) |
| Auth URL | `http://127.0.0.1:8180/realms/clingrove/protocol/openid-connect/auth` |
| Access Token URL | `http://127.0.0.1:8180/realms/clingrove/protocol/openid-connect/token` |
| Client ID | `clingrove-web` |
| Client Secret | _empty_ (public client) |
| Code Challenge Method | `SHA-256` (S256) |
| Code Verifier | _empty_ (let the tool generate it) |
| Callback / Redirect URL | `http://app.localhost:8080/callback` (must match `CLINGROVE_WEB_BASE_URL/*`) |
| Authorize using browser | **off** (Postman's `oauth.pstmn.io` callback is not an allowed redirect URI) |
| Scope | `openid` |
| Client Authentication | Send client credentials in body |
| Header prefix | `Bearer` |

The tool's own login window catches the redirect to `app.localhost:8080/callback`, so it does not
matter that the gateway answers on that port. Between users, clear cookies for `127.0.0.1`
(Postman: *Cookies* → delete `127.0.0.1:8180`; Insomnia: *Cookies* → clear) or the Keycloak
session logs you in again as the previous user.

## Steps

### 1. doctor.a (MFA_REQUIRED): first login forces TOTP setup

1. *Get New Access Token*; log in as `doctor.a@dev.local` with the dev password.
2. Keycloak shows **Mobile Authenticator Setup**. Scan the QR code with the app (do not save
   or share it), enter the 6-digit code and a device name, submit.
3. The tool receives a token. Send `GET /api/v1/echo/me`.

**Expect:** TOTP setup is shown before any token is issued; then `200`, body with
`orgId = 3f6c2a1e-8b4d-4e7a-9c15-2d8e6f0a4b71` (org A), `roles = ["DOCTOR"]`,
`contextType = "USER"`.

### 2. doctor.a again: OTP code asked at every login

1. Clear cookies, *Get New Access Token*, log in as `doctor.a@dev.local`.
2. Keycloak asks for a one-time code. Enter a wrong code (e.g. `000000`).
3. Enter the right code from the app.
4. Send `GET /api/v1/echo/me`.

**Expect:** wrong code → *Invalid authenticator code*, no token; right code → token;
echo `200` as in step 1.

### 3. receptionist.a (no MFA_REQUIRED): no OTP, roles enforced

1. Clear cookies, *Get New Access Token*, log in as `receptionist.a@dev.local`.
2. Send `GET /api/v1/echo/me`, then change the URL to `GET /api/v1/echo/doctor-only` and send.

**Expect:** no TOTP setup and no OTP prompt, token right after the password; `/echo/me` →
`200`, `roles = ["RECEPTIONIST"]`, org A; `/echo/doctor-only` → `403`.

### 4. Guard rails: no token, no PKCE, no password grant

1. Set auth to *No Auth* and send `GET /api/v1/echo/me`.
2. In the OAuth 2.0 settings, change grant type to plain **Authorization Code** (no PKCE) and
   try *Get New Access Token*.
3. Change grant type to **Password Credentials** with client `clingrove-web` and user
   `doctor.a@dev.local`, try *Get New Access Token*.

**Expect:** (1) `401`, `Content-Type: application/problem+json`; (2) Keycloak refuses:
`Missing parameter: code_challenge_method`, no token; (3) refused with `unauthorized_client`
(direct access grants are off for `clingrove-web`), no token.

## Results

| # | Step | Expected | Result (PASS/FAIL) | Notes |
|---|------|----------|--------------------|-------|
| 1 | doctor.a first login | TOTP setup forced; echo `200`, org A, `[DOCTOR]`, `USER` | | |
| 2 | doctor.a second login | OTP asked; wrong code refused; right code → echo `200` | | |
| 3 | receptionist.a login | no OTP; echo `200` `[RECEPTIONIST]`; `/doctor-only` → `403` | | |
| 4 | Guard rails | no token `401` Problem Details; no PKCE refused; password grant refused | | |

No screenshots are attached; no tokens, codes, TOTP secrets or QR codes were recorded.

## Cleanup

`doctor.a` now has a TOTP credential, and the password grant used by `make test-e3` would then
need a code too. Remove it before running the automated tests again, either:

- Keycloak admin console `http://127.0.0.1:8180/admin/` (user `kcadmin`, password in
  `secrets/kc_admin`) → realm `clingrove` → *Users* → `doctor.a@dev.local` → *Credentials* →
  delete the `otp` credential; or
- `RESET_CONFIRM=yes make reset` (deletes all stack volumes).

Also delete the `Clingrove` entry from the authenticator app and the token from
Postman/Insomnia (*Manage Tokens* → delete).
