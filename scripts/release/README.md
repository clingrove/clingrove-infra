# Release script

`release.sh` publishes a new version of one Clingrove repo. For a service, that means a Docker
image in GHCR (GitHub's image registry) that the VPS can pull, for example
`ghcr.io/clingrove/clingrove-patient:0.1.0`.

Doing it by hand takes about ten commands and some checking. The script does them in order and
stops at the first problem.

## Two ways to run it

| Command | What it does | Changes anything? |
| --- | --- | --- |
| `scripts/release/release.sh patient 0.1.0 --dry-run` | **Practice run.** Runs all the checks (and the scan), then stops. Tells you whether the repo is ready to release. | **No.** Safe to run any time, as often as you like. |
| `scripts/release/release.sh patient 0.1.0` | **Real release.** Runs the same checks, then asks you to type `v0.1.0`. Only then does it create the tag, which starts the image build on GitHub. It waits for the build and checks the image. | **Yes.** Creates tag `v0.1.0` and a GitHub Release. Can't be undone (see "What the script never does"). |

Start with `--dry-run`. When it ends with "all checks passed", run the same command without
`--dry-run`.

If you change your mind at the "Type v0.1.0" question, type anything else (or press Ctrl+C) and
nothing is created.

## Usage

```bash
cd clingrove-infra
scripts/release/release.sh <service> [version] [--dry-run] [--no-scan]
```

- **service:** which repo to release (table below).
- **version:** `X.Y.Z`, for example `0.1.0`. Default `0.1.0`. The Git tag is the version with a
  `v` in front: `v0.1.0`.
- **--dry-run:** checks only, nothing is created.
- **--no-scan:** skip the local security scan (step 2). Use it when `grype` isn't installed.

Note: keycloak `v0.1.0` is an old tag with no images; its first image release is `0.1.1`.

| Service | Repo | What a release publishes |
| --- | --- | --- |
| `tenant-admin` | clingrove-tenant-admin | image `ghcr.io/clingrove/clingrove-tenant-admin:X.Y.Z` |
| `patient` | clingrove-patient | image `ghcr.io/clingrove/clingrove-patient:X.Y.Z` |
| `gateway` | clingrove-api-gateway | image `ghcr.io/clingrove/clingrove-api-gateway:X.Y.Z` |
| `ocr` | clingrove-ocr | image `ghcr.io/clingrove/clingrove-ocr:X.Y.Z` |
| `web` | clingrove-web | three images: `clingrove-web-clinic`, `clingrove-web-platform`, `clingrove-web-intake`, all `:X.Y.Z` |
| `keycloak` | clingrove-keycloak | two images: `clingrove-keycloak` (server + login theme) and `clingrove-keycloak-config` (realm setup, `realm/base` only), both `:X.Y.Z` |

## Before you start (once)

| You need | Why | How to check |
| --- | --- | --- |
| `gh` logged in | The script talks to GitHub through it | `gh auth status` |
| `git`, `docker` | Build and inspect images | `docker info` |
| `grype` (optional) | Security scan in step 2 | `grype version`. Without it, add `--no-scan` |
| Read access to packages | Step 5 checks the image in GHCR | `gh auth refresh -s read:packages` |
| The service repos next to this one | Step 2 builds from them | `ls ../clingrove-patient` |

## What happens, step by step

### Step 1: Checks (both modes)

Each line prints `ok` or `FAIL`. If any line fails, the script stops and creates nothing.

| Check | Why it matters | If it fails |
| --- | --- | --- |
| **No open PRs** | An open PR means work in progress that might belong in this version. | Merge or close the PR, or wait. |
| **CI on main is green, and ran on main's latest commit** | The version must be code that builds and passes its tests. If CI is still running, the result isn't known yet. | "still in_progress": wait a few minutes and run again. "failure": fix main first. |
| **The tag doesn't exist yet** | A version number is used once. `0.1.0` must always mean the same code. | Use the next version, e.g. `0.1.1`. |
| **The repo has `.github/workflows/release.yml`, and it runs on tags `v*`** | That workflow builds and pushes the image when the tag is pushed. Without it, a tag builds nothing. | Add the workflow in a PR (as was done for the gateway, CLG-244). |
| **web only: release.yml builds all three apps** | Otherwise one image would be missing. | Add the app to the `matrix` in release.yml (as in CLG-245). |
| **keycloak only: release.yml builds both images** | `clingrove-keycloak` and `clingrove-keycloak-config` must both be built. | If an image was renamed, update this script. |
| **Java services only: the last clingrove-ocr release run is green** | tenant-admin, patient, gateway and ocr all use the same shared build workflow. If it is broken for OCR, it is broken for everyone. | Look at the OCR run and fix the shared workflow first. |

### Step 2: Security scan (Java services and keycloak, unless `--no-scan`)

The image build on GitHub runs a security scan and **stops if it finds a critical vulnerability**.
If that happens after the tag is pushed, the version number is used up with no image. So the script
runs the same scan on your machine first:

1. It takes the exact commit that passed step 1, in a temporary folder. Your own checkout (branch,
   uncommitted changes) is not touched.
2. Builds the jar (`./gradlew check bootJar`, Java services only) and the Docker image(s).
3. Scans the image with `grype`. Accepted findings listed in the repo's `.grype.yaml` are ignored,
   like on GitHub.

If the scan finds a critical problem: update the base image in the Dockerfile, or, if there is no
fix yet, add the finding to `.grype.yaml` with a reason (see clingrove-ocr), in a PR. Then run again.

**`--dry-run` stops here** and prints "all checks passed, nothing was created".

### Step 3: Create the tag and the GitHub Release (real run only)

The script shows the commit and the command it will run:

```text
  commit:  de8005a...
  command: gh release create v0.1.0 -R clingrove/clingrove-patient --target de8005a... --title 0.1.0 --generate-notes
  Type v0.1.0 to create the release:
```

After you type `v0.1.0`, GitHub creates the tag on **that exact commit** (even if someone merges
something meanwhile) and a Release page listing the PRs since the last version. Pushing the tag starts
the repo's `release.yml` on GitHub.

### Step 4: Watch the build (real run only)

The script finds the `release.yml` run for the tag and follows it until it ends (a few minutes; web
builds three images). If it fails, it prints the end of the error log and stops.

### Step 5: Check the images (real run only)

For each image (two for keycloak, three for web) it asks GHCR for `image:X.Y.Z` and prints its digest (`sha256:...`, a fingerprint
of the exact image). At the end it prints a short report to paste into the Notion task's Notes:

```text
  commit:  de8005a...
  run:     https://github.com/clingrove/clingrove-patient/actions/runs/...
  image:   ghcr.io/clingrove/clingrove-patient:0.1.0@sha256:...
```

## Check that all images are ready: `check-images.sh`

After releasing, check in one go that every service's images are in GHCR, so the VPS can pull them.
It only reads; it creates nothing.

```bash
scripts/release/check-images.sh                              # latest release (or highest tag) of every repo
scripts/release/check-images.sh tenant-admin=0.1.1 web=0.1.0 # these versions, the rest latest
scripts/release/check-images.sh --env                        # also print lines for the infra .env
```

For each service it shows:

- the release tag and the commit it points to;
- whether that tag's release run on GitHub is green;
- each image (`image:X.Y.Z`) and its digest (`sha256:...`).

It ends with **READY** (exit code 0) or **NOT READY** (exit code 1, the `FAIL` lines say what is
missing).

`--env` prints lines like `PATIENT_IMAGE=ghcr.io/clingrove/clingrove-patient:0.1.1@sha256:...`
for the variables the infra Makefile already knows (`TENANT_ADMIN_IMAGE`, `PATIENT_IMAGE`,
`OCR_IMAGE`, `WEB_CLINIC_IMAGE`, `WEB_PLATFORM_IMAGE`). The gateway and web-intake images have
no variable yet; they are printed as comments.

## Pin the images for the stack: `pin-images.sh`

The stack runs released images **by digest**, never by tag alone. A tag like `0.1.1` is a label
that could be moved; a digest (`sha256:...`) is the fingerprint of one exact image. All pins live
in one committed file, `deploy/images.env`, so a release changes exactly that file.

```bash
scripts/release/pin-images.sh                   # pin the latest release (or highest tag) of every repo
scripts/release/pin-images.sh patient=0.1.1     # this version, the rest latest
scripts/release/pin-images.sh --dry-run         # print the file, don't write it
```

For each image it asks GHCR for `image:X.Y.Z` and its digest, and prints `ok` or `FAIL`.

- **All found:** it writes `deploy/images.env` and ends with **PINNED** (exit code 0).
- **Anything missing** (no tag, image not pushed yet, release build still running): it ends with
  **NOT PINNED** (exit code 1) and leaves `deploy/images.env` as it was.

The file has one line per image, sorted, behind a header saying it is generated:

```text
# Generated by scripts/release/pin-images.sh: do not edit by hand.
# Released Clingrove images, pinned by digest (image:version@sha256:digest).
GATEWAY_IMAGE=ghcr.io/clingrove/clingrove-api-gateway:0.1.3@sha256:...
KEYCLOAK_CONFIG_IMAGE=ghcr.io/clingrove/clingrove-keycloak-config:0.1.4@sha256:...
KEYCLOAK_IMAGE=ghcr.io/clingrove/clingrove-keycloak:0.1.4@sha256:...
OCR_IMAGE=...
PATIENT_IMAGE=...
TENANT_ADMIN_IMAGE=...
WEB_CLINIC_IMAGE=...
WEB_INTAKE_IMAGE=...
WEB_PLATFORM_IMAGE=...
```

Running it twice with no new release gives the same file (no date in it), so `git diff` shows
exactly which images a release changed. After a release:

1. `scripts/release/release.sh <service> <version>` and wait until it ends.
2. `scripts/release/pin-images.sh`.
3. Commit `deploy/images.env` in a PR.

It does not use `check-images.sh`; run that one when you also want to see the release runs.

## What the script never does

- **It never moves, deletes or reuses a tag.** Once `v0.1.0` exists, it stays on that commit
  forever. That way `0.1.0` means the same code on your laptop, in GHCR and on the VPS.
- **If a release build fails, don't fix the tag. Release the next version.** Fix the problem in a PR,
  merge it, and run `release.sh <service> 0.1.1`.
- **It changes no code and opens no PRs.** If a check fails because something is missing in a repo
  (like a release workflow), fix it there in a PR first, then run the script again.
- **It never creates anything without your "yes".** The tag is only created after you type it.

## Examples

```bash
# Is patient ready? (no changes)
scripts/release/release.sh patient 0.1.0 --dry-run

# Same, without grype installed
scripts/release/release.sh patient 0.1.0 --dry-run --no-scan

# Release it
scripts/release/release.sh patient 0.1.0

# A release build failed for 0.1.0: fix it in a PR, then
scripts/release/release.sh patient 0.1.1

# Keycloak: two images (v0.1.0 is an old tag without images)
scripts/release/release.sh keycloak 0.1.1
```
