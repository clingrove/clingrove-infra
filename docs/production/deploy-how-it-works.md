# How a staging deploy works

What `make deploy-staging` does, step by step, and why. To run it, set it up or fix an error, use
[Deploying to staging](deploy.md).

**Contents**

- [In short](#in-short)
- [Words used here](#words-used-here)
- [The whole flow](#the-whole-flow)
- [Which script runs which](#which-script-runs-which)
- [What goes to the server](#what-goes-to-the-server)
- [On your laptop](#on-your-laptop)
- [Between the laptop and the server](#between-the-laptop-and-the-server)
- [On the server](#on-the-server)
- [Going back](#going-back)
- [Each script in detail](#each-script-in-detail)
- [What you see on the screen](#what-you-see-on-the-screen)
- [What it does not do](#what-it-does-not-do)

## In short

```bash
make deploy-staging VERSION=1.4.0 STAGING_SSH=<ssh target>
```

It takes the files of the tag `v1.4.0`, checks them on your laptop, sends them to the staging server
and deploys them there. If the new version does not work, it puts the last version that worked back.

It builds nothing. The images are already on GHCR, and `deploy/images.env` in the tag names each
Clingrove image by digest, so staging runs exactly those images.

## Words used here

| Word | Meaning |
|---|---|
| **Tag** | A fixed name for one commit in git, for example `v1.4.0` |
| **Docker Swarm** | The part of Docker that runs the services on the server and restarts them |
| **Stack** | All services of Clingrove together. Its name in Swarm is `clingrove` |
| **GHCR** | GitHub's image store, where the released Clingrove images are |
| **Digest** | The fingerprint of an image (`sha256:...`). A version name can be moved to another image, a digest cannot |
| **Caddy** | The web server in front of everything. It handles HTTPS on ports 80 and 443 |
| **Realm** | Keycloak's space for our users, roles and apps |
| **Mailpit** | Catches every email on staging, so nothing is really sent |
| **Migration** | A change to the database tables that a service makes when it starts |

## The whole flow

```mermaid
flowchart TD
  subgraph laptop["Your laptop: deploy.sh"]
    tag["Check the tag, take its files"] --> settings["Check staging.env and the stack files"]
    settings --> kc["Add the Keycloak permissions script"]
    kc --> send["Send everything over SSH"]
  end

  subgraph server["Staging server: deploy-remote.sh"]
    checks["Lock and checks"] --> pull["Download the images"]
    pull --> deploy["docker stack deploy"]
    deploy --> setup["Load the realm, set permissions, check the database"]
    setup --> wait["Wait until every service is healthy"]
    wait --> open["Open the four addresses through Caddy"]
  end

  send --> checks
  open --> pass(["PASS"])
  deploy & setup & wait & open -.->|"fails"| before{"Did a version work before?"}
  before -->|"yes"| back["Put that version back, once"]
  before -->|"no, first deploy"| leave["Leave the stack as it is"]
  back --> fail(["The command ends with an error"])
  leave --> fail
```

A failure before `docker stack deploy` stops the command, and the running version is not touched.

## Which script runs which

You start one command. It starts the other scripts for you:

```mermaid
flowchart TD
  make["make deploy-staging"] --> dep["deploy.sh"]

  subgraph laptop["Your laptop"]
    dep --> check["check.sh"]
  end

  subgraph server["Staging server"]
    remote["deploy-remote.sh"] --> load["stack_load_env in lib.sh"]
    load --> web["render-web-config.sh"]
    load --> hashes["config-hashes.sh"]
    remote --> perms["keycloak-permissions.sh"]
    perms --> apply["apply-admin-permissions.sh"]
    remote --> db["db-check.sh"]
  end

  dep ==>|"SSH"| remote
```

`deploy.sh` and `check.sh` use `stack_load_env` on the laptop too, to check the files. What each script
does is in [Each script in detail](#each-script-in-detail).

## What goes to the server

`deploy.sh` packs one folder and sends it over SSH as one compressed stream. In it are **all files of the
repo at the tag**, plus three files that are not in the tag:

| File on the server | Taken from |
|---|---|
| All files of this repo | The tag `vX.Y.Z`, never your working folder |
| `stack/env/staging.env` | Your working folder. It is not in git |
| `deploy/apply-admin-permissions.sh` | `../clingrove-keycloak`, from the tag of the pinned Keycloak image |
| `RELEASE` | Written by `deploy.sh`: the version and its commit |

So a change that is not in the tag is not deployed, except a change in `staging.env`.

The whole repo is sent because that is simple, but the deploy uses only these files:

| Files | Used for |
|---|---|
| `stack/stack.yml`, `stack/stack.proxy.yml`, `stack/stack.staging.yml` | The services, networks and volumes |
| `stack/env/staging.env` | The settings: addresses, email, memory limits |
| `deploy/images.env` | Which Clingrove images to run |
| `stack/web/*.config.json.tmpl` | The settings files of the clinic and platform web apps |
| `db/` (5 files) | Creating the databases and logins on an empty server, and the list for `db-check.sh` |
| `config/caddy/Caddyfile` | Caddy: addresses and HTTPS |
| `config/rabbitmq/rabbitmq.conf` | RabbitMQ |
| `config/loki/`, `config/alloy/`, `config/grafana/` | Log collection. Stored in Swarm, but these services are off on staging |
| `scripts/stack/`: `deploy-remote.sh`, `lib.sh`, `render-web-config.sh`, `config-hashes.sh`, `keycloak-permissions.sh`, `db-check.sh` | The deploy itself |
| `scripts/secrets-lib.sh` | Functions that `lib.sh` loads |
| `deploy/apply-admin-permissions.sh` | tenant-admin's permissions in Keycloak |
| `RELEASE` | Checking that the folder holds the version you asked for |

The rest, such as `docs/`, `tests/`, `compose.yml` and the `Makefile`, is there but the deploy does not
use it.

**Where they go.** First to `/opt/clingrove/incoming/<version>-<time>-<number>/`. When the checks pass and
the images are downloaded, the folder moves to `/opt/clingrove/releases/X.Y.Z/`. `staging.env` is also
copied to `/opt/clingrove/env/staging.env`. If a check fails, the sent files are deleted.

**Never sent:**

| What | Why |
|---|---|
| `secrets/` | These are the passwords of your laptop. The server has its own, as Docker secrets ([Secrets on a server](secrets.md)) |
| `stack/env/production.env` | Only read on your laptop, to compare addresses |
| `generated/` | Made again on the server, from the files above |
| `.git` | The server needs the files, not the history |
| Docker images and source code of the services | The server downloads the images from their registries, such as GHCR |

## On your laptop

`scripts/stack/deploy.sh`:

1. **Input.** `VERSION` is three numbers without `v`, `STAGING_SSH` is set, and `git`, `ssh`, `tar`,
   `jq` and `docker` are installed.
2. **Tag.** It exists here and is the same commit on GitHub.
3. **Settings.** Every problem in `staging.env` is listed by name, never with its value:

   | Check | Why |
   |---|---|
   | Required values are set, and none is still an example | A missing value would fail later, on the server |
   | `CLINGROVE_ENV` is `staging` | The file of another environment is refused |
   | No host is the same as in `production.env`, if you have that file | Staging must not take a production address |
   | `SMTP_HOST` is `mailpit` | Real people must not get emails from staging |
   | `KEYCLOAK_ADMIN_CIDRS` is not open to everyone | It protects the Keycloak admin pages |
   | `PLATFORM_TRUSTED_PROXIES` is the same as `EDGE_SUBNET` | The gateway must trust the network Caddy is on |
   | Each `_URL` is `https://` plus its `_HOST` | Both must name the same address |

4. **Stack files.** The checks of `make stack-check` on the files of the tag, then
   `docker compose config` with your settings.
5. **Keycloak script.** Added from the matching clingrove-keycloak tag.

## Between the laptop and the server

The files go to a new folder in `/opt/clingrove/incoming`. The server script then starts in a session
of its own, separate from your connection:

```mermaid
sequenceDiagram
  participant L as Your laptop
  participant S as Staging server
  participant D as Deploy on the server
  L->>S: Send the files over SSH
  S->>D: Start the deploy on its own
  L->>S: Show me the output
  S-->>L: Output, line by line
  Note over L,S: The connection drops
  Note over D: The deploy goes on
  L->>S: Connect again, show the rest
  S-->>L: The missed lines, then the exit code
```

- **The connection drops:** the deploy goes on. Your laptop connects again and shows the rest.
- **You press Ctrl+C while it shows the server's output:** only the watching stops, not the deploy.

## On the server

`scripts/stack/deploy-remote.sh`. Steps 1 to 3 do not touch the running version:

1. **Lock.** A second deploy at the same time is refused.
2. **Checks.** The server is a Swarm manager, every secret exists and is labelled for staging, ports
   80 and 443 are free or used by our Caddy, and at least 10 GB of disk is free.
3. **Images.** All are downloaded first, so a missing image cannot stop a deploy halfway.

From here the stack changes:

4. **Deploy.** The files move to `/opt/clingrove/releases/X.Y.Z`. `docker stack deploy` then merges
   three stack files:

   | File | Adds |
   |---|---|
   | `stack/stack.yml` | The services |
   | `stack/stack.proxy.yml` | Caddy, for HTTPS |
   | `stack/stack.staging.yml` | Mailpit, and 0 tasks for Loki, Alloy and Grafana |

5. **Keycloak and database.** `keycloak-config` loads the realm. It runs on every deploy, also when
   nothing in it changed. Then tenant-admin gets its admin permissions, and `db-check.sh` checks that
   every database, role and extension is there.
6. **Services.** Every service must be healthy and run the digest of this version. This matters
   because Swarm can put an old container back by itself: the service is then healthy, but on the
   wrong version.
7. **Addresses.** The server opens the four addresses through its own Caddy, for up to 3 minutes:

   | Address | Accepted answer |
   |---|---|
   | `APP_HOST`, `INTAKE_HOST` | 200 |
   | `PLATFORM_HOST` | 200, 403 or 404: the server itself may not be on the allow-list |
   | `AUTH_HOST`, path `/realms/clingrove` | 200 |

   This does not test DNS or the firewall: open the site from your own browser too.

Then the version is written to `/opt/clingrove/current`, and only the last 5 release folders are kept.

`DEPLOY_WAIT_SECONDS` (900) is the limit of one wait for services. A deploy has more than one wait, so
the whole command can take longer than 15 minutes.

## Going back

When a service does not become healthy or an address does not answer, the command shows the state and
the filtered last log lines of the services involved. When `docker stack deploy` or the database check
fails, you see only the output of that step.

What happens next depends on the last version that worked:

| Situation | What happens |
|---|---|
| Another version worked before | That version is deployed again, with the settings it had |
| The same version worked before, and you sent it again | It is deployed again with its earlier files and settings |
| First deploy | Nothing to go back to: the stack is left as it is |
| Going back fails too | It stops and says `GOING BACK ... FAILED TOO` |

Going back is tried once, with the same steps 4 to 7. The command still ends with an error when it
works, because the version you asked for is not running.

**Database migrations are not undone.** The old version then runs on the changed tables. See
[When a deploy fails](deploy.md#when-a-deploy-fails).

## Each script in detail

### deploy.sh

- **Runs on:** your laptop, started by `make deploy-staging`.
- **Does:** checks the tag, the settings and the stack files, collects everything in a temporary folder,
  sends it over SSH, and shows the server's output until the deploy ends.
- **Changes:** nothing in your repo. The temporary folder is deleted at the end.
- **If it fails:** a failed check stops it before anything is sent.

### check.sh

- **Runs on:** your laptop, started by `deploy.sh` on the files of the tag. It is also
  `make stack-check`.
- **Does:** reads the stack files and checks the rules they must follow. For staging, for example: only
  Caddy opens ports, and only 80 and 443; every image has a digest; Mailpit cannot be reached from the
  internet; every secret the stack needs is one that `create-secrets.sh` can make.
- **Changes:** nothing. It needs no secrets and no running stack.
- **If it fails:** the failed checks are shown and nothing is sent.

### deploy-remote.sh

- **Runs on:** the server, started by `deploy.sh`. You can also start it by hand to
  [go back](deploy.md#going-back-by-hand).
- **Does:** steps 1 to 7 of [On the server](#on-the-server), and going back.
- **Changes:** the running stack, the folders in `/opt/clingrove`, and one line in
  `/var/log/clingrove-deploy.log`.
- **If it fails:** before step 4 nothing has changed. After that it [goes back](#going-back).

### lib.sh

Not a command of its own: a file of functions that the other scripts load. The important ones here:

| Function | What it does |
|---|---|
| `stack_load_env` | Runs the next two scripts, then loads `staging.env`, `images.env` and the hashes |
| `stack_pull_images` | Downloads each image, and stops at the first that fails |
| `stack_wait_services` | Waits until every service is ready, two checks in a row |
| `stack_report_failure` | Shows the state and last log lines of a service that failed |
| `stack_log_filter` | Masks passwords, tokens, email addresses, long numbers and Arabic text in those lines |

### render-web-config.sh

- **Runs on:** the server, and on the laptop during the checks.
- **Does:** writes the settings file (`config.json`) of the clinic and platform web apps, with the
  addresses from `staging.env`. This way the same image works on every environment.
- **Changes:** only files in `generated/web/`.
- **If it fails:** an address is missing or wrong in `staging.env`.

### config-hashes.sh

- **Runs on:** the same places, right after `render-web-config.sh`.
- **Does:** makes a short fingerprint of every config file, such as the `Caddyfile`. The fingerprint is
  part of the config's name in Swarm. Swarm cannot change a config in place, so a changed file gets a
  new name, and only the services that use it are restarted.
- **Changes:** nothing. It prints the fingerprints.
- **If it fails:** a file is missing or has Windows line endings.

### keycloak-config

- **Runs on:** the server, as a service of the stack. It is an image, not a script of this repo.
- **Does:** waits until Keycloak answers, then loads the realm: roles, apps, email settings. It runs
  once and stops.
- **Changes:** the realm `clingrove` in Keycloak. It adds no dev users.
- **If it fails:** Swarm tries again up to 3 times, then the deploy fails.

### keycloak-permissions.sh and apply-admin-permissions.sh

- **Runs on:** the server, after `keycloak-config` has completed.
- **Does:** `keycloak-permissions.sh` starts a small temporary service inside the private network
  `internal`, because the Keycloak admin pages are closed to the internet. In it,
  `apply-admin-permissions.sh` lets tenant-admin manage users and give them the roles `ORG_ADMIN`,
  `DOCTOR` and `RECEPTIONIST`, never `SUPER_USER`.
- **Changes:** only these permissions. What is already right stays as it is, and the temporary service
  is removed.
- **If it fails:** the deploy fails. More: [Keycloak setup](keycloak-setup.md#how-it-works).

### db-check.sh

- **Runs on:** the server, after the Keycloak permissions.
- **Does:** compares postgres with the lists in `db/`: every database, role and extension must exist.
  It also checks the access rights, so that no service login can go around the rules that keep
  organisations apart.
- **Changes:** nothing. It only reads.
- **If it fails:** the lines `MISSING` or `WRONG` name the problem, and the deploy fails. More:
  [Database on the stack](database.md).

## What you see on the screen

Lines that start with `deploy-staging:` come from your laptop, lines with `deploy:` from the server.
These examples are shortened, and the numbers are only examples.

A deploy that works:

```text
deploy-staging: files of v1.4.0 (3f2a91c07be4)
deploy-staging: settings checked
deploy-staging: stack files checked; memory limits: 8320 MiB in total
deploy-staging: sending 1.4.0
deploy: checks passed (44 secrets, 41 GB free)
deploy: images pulled (14)
deploy: stack clingrove deployed; waiting up to 15 minutes for the services
deploy: keycloak-config has completed
stack-keycloak-permissions: PASS the admin permissions of tenant-admin are in place
deploy: every service runs the image of this version and is healthy
deploy: APP_HOST answers through Caddy (HTTP 200)
deploy: PASS version 1.4.0 is running
deploy-staging: PASS 1.4.0 is running on staging
```

A deploy where `patient` does not start, and the old version comes back:

```text
deploy: FAIL update failed and was rolled back or paused: patient
deploy: version 1.4.0 failed, see above
deploy: going back to 1.3.0, with the settings it had (database migrations are not undone)
deploy: every service runs the image of this version and is healthy
deploy: FAIL version 1.4.0 did not work; 1.3.0 is running again
deploy-staging: FAIL exit code 1 from the server, see above
```

## What it does not do

- **Build or publish images.** They must be on GHCR already.
- **Create the Docker secrets.** Do that before the first deploy: [Secrets on a server](secrets.md).
- **Create the first Super User.** Do that after it: [Keycloak setup](keycloak-setup.md#step-2-a-super-user).
- **Add a database, role or extension to a server that already has data.** The database check fails
  and it goes back. The steps by hand are in [Common problems](deploy.md#common-problems).
- **Avoid a break.** A service that changes stops before its new container starts.
- **Deploy to production.** Only `staging` is accepted.
