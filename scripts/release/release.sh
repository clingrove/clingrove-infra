#!/usr/bin/env bash
# Release one Clingrove repo: checks, optional image scan, GitHub Release (tag vX.Y.Z), watch the
# release run, verify the images in GHCR. Same steps as the E11 release tasks in Notion.
#
#   scripts/release/release.sh <service> [version] [--dry-run] [--no-scan]
#
#   service   tenant-admin | patient | gateway | ocr | web | keycloak
#   version   X.Y.Z (default 0.1.0); the tag is vX.Y.Z
#   --dry-run run the checks (and the scan) only; create nothing
#   --no-scan skip the local build and grype scan (Java services and keycloak)
#
# Tools: gh (logged in; read:packages to verify images), git, docker, and grype for the scan.
# The service repo is a sibling checkout (../clingrove-<name>), override with CLINGROVE_<NAME>_DIR
# as in the Makefile. The scan builds origin/main in a temporary git worktree, so the checkout's
# own branch and changes are left alone.
#
# Never moves, deletes or reuses a tag. If a release run fails, fix it and release the next version.
set -euo pipefail

cd "$(dirname "$0")/../.."
ROOT="$(cd .. && pwd)"
ORG=clingrove

usage() { sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

service="" version="0.1.0" dry_run=0 scan=1
for arg in "$@"; do
  case "$arg" in
    --dry-run) dry_run=1 ;;
    --no-scan) scan=0 ;;
    -h|--help) usage 0 ;;
    -*) echo "unknown option: $arg" >&2; usage 1 ;;
    *) if [[ -z "$service" ]]; then service="$arg"; else version="$arg"; fi ;;
  esac
done
[[ -n "$service" ]] || usage 1
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version must be X.Y.Z, got '$version'" >&2; exit 1; }
tag="v$version"

# kind: java = shared service-release.yml (one image, scanned); web = one image per app;
# docker = own release.yml, one image per Dockerfile, scanned (keycloak: server and realm config).
case "$service" in
  tenant-admin) repo=clingrove-tenant-admin; kind=java; dir="${CLINGROVE_TENANT_ADMIN_DIR:-}" ;;
  patient)      repo=clingrove-patient;      kind=java; dir="${CLINGROVE_PATIENT_DIR:-}" ;;
  gateway)      repo=clingrove-api-gateway;  kind=java; dir="${CLINGROVE_GATEWAY_DIR:-}" ;;
  ocr)          repo=clingrove-ocr;          kind=java; dir="${CLINGROVE_OCR_DIR:-}" ;;
  web)          repo=clingrove-web;          kind=web;  dir="${CLINGROVE_WEB_DIR:-}" ;;
  keycloak)     repo=clingrove-keycloak;     kind=docker; dir="${CLINGROVE_KEYCLOAK_DIR:-}" ;;
  *) echo "unknown service: $service" >&2; usage 1 ;;
esac
# A relative dir (as in the Makefile, ../clingrove-x) is relative to this repo.
dir="${dir:-$ROOT/$repo}"
gh_repo="$ORG/$repo"
web_apps=(clinic platform intake)

images=()
dockerfiles=()   # kind docker: the Dockerfile of each image, same order as images
case "$kind" in
  java) images=("ghcr.io/$ORG/$repo") ;;
  web)  for app in "${web_apps[@]}"; do images+=("ghcr.io/$ORG/clingrove-web-$app"); done ;;
  docker)
    images=("ghcr.io/$ORG/clingrove-keycloak" "ghcr.io/$ORG/clingrove-keycloak-config")
    dockerfiles=("docker/keycloak/Dockerfile" "docker/keycloak-config/Dockerfile") ;;
esac

failed=0
step() { printf '\n== %s\n' "$1"; }
ok()   { printf '  ok    %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failed=1; }
die()  { printf '\nERROR: %s\n' "$1" >&2; exit 1; }

for tool in gh git docker; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool not found"
done
gh auth status >/dev/null 2>&1 || die "gh is not logged in: run gh auth login"

# ---------------------------------------------------------------------------------------------
step "1. Pre-checks ($gh_repo, $tag)"

main_sha="$(gh api "repos/$gh_repo/commits/main" --jq .sha)"
ok "main is $(gh api "repos/$gh_repo/commits/$main_sha" --jq '.sha[0:7] + " " + (.commit.message | split("\n")[0])')"

open_prs="$(gh pr list -R "$gh_repo" --state open --json number,title --jq '.[] | "#\(.number) \(.title)"')"
if [[ -z "$open_prs" ]]; then ok "no open PRs"; else fail "open PRs:"; printf '        %s\n' "$open_prs"; fi

ci="$(gh run list -R "$gh_repo" --workflow ci.yml --branch main --event push --limit 1 \
      --json status,conclusion,headSha,url \
      --jq '.[0] | "\(.status) \(if (.conclusion // "") == "" then "-" else .conclusion end) \(.headSha) \(.url)"' 2>/dev/null || true)"
read -r ci_status ci_conclusion ci_sha ci_url <<<"${ci:-none - none none}"
if [[ "$ci_status" != completed ]]; then
  fail "CI on main is still '$ci_status' ($ci_url): wait for it and run again"
elif [[ "$ci_conclusion" != success ]]; then
  fail "CI on main is '$ci_conclusion' ($ci_url)"
elif [[ "$ci_sha" != "$main_sha" ]]; then
  fail "latest CI run is not for main's head (${ci_sha:0:7}); wait for CI on ${main_sha:0:7}"
else
  ok "CI on main is green ($ci_url)"
fi

if gh api "repos/$gh_repo/git/ref/tags/$tag" >/dev/null 2>&1; then
  fail "tag $tag already exists: pick the next version, never reuse a tag"
else
  ok "tag $tag does not exist"
fi

# A missing file is a 404; gh then prints the error body, so drop the output.
release_yml="$(gh api -H 'Accept: application/vnd.github.raw' \
               "repos/$gh_repo/contents/.github/workflows/release.yml?ref=$main_sha" 2>/dev/null)" || release_yml=""
if [[ -z "$release_yml" ]]; then
  fail "no .github/workflows/release.yml on main: a tag would build nothing"
elif ! grep -q "v\*" <<<"$release_yml"; then
  fail "release.yml does not run on tags v*"
else
  ok "release.yml runs on tags v*"
fi

if [[ "$kind" == docker && -n "$release_yml" ]]; then
  for image in "${images[@]}"; do
    name="${image##*/}"
    if grep -Eq "image: $name\s*$" <<<"$release_yml"; then ok "release.yml builds $name"
    else fail "release.yml does not build $name (update this script if the image was renamed)"; fi
  done
fi

if [[ "$kind" == web && -n "$release_yml" ]]; then
  for app in "${web_apps[@]}"; do
    if grep -Eq "app: \[.*\b$app\b.*\]" <<<"$release_yml"; then ok "release.yml builds $app"
    else fail "release.yml does not build $app (add it to the matrix)"; fi
  done
fi

if [[ "$kind" == java && "$repo" != clingrove-ocr ]]; then
  ocr="$(gh run list -R "$ORG/clingrove-ocr" --workflow release.yml --limit 1 \
         --json status,conclusion,headBranch,url --jq '.[0] | "\(.status) \(if (.conclusion // "") == "" then "-" else .conclusion end) \(.headBranch) \(.url)"' 2>/dev/null || true)"
  read -r ocr_status ocr_conclusion ocr_tag ocr_url <<<"$ocr"
  if [[ "$ocr_status" == completed && "$ocr_conclusion" == success ]]; then
    ok "latest clingrove-ocr release run ($ocr_tag) is green (shared workflow)"
  elif [[ "$ocr_status" == completed ]]; then
    fail "latest clingrove-ocr release run ($ocr_tag) is '$ocr_conclusion' (shared workflow): $ocr_url"
  else
    fail "latest clingrove-ocr release run (${ocr_tag:-none}) is still '${ocr_status:-missing}' (shared workflow): ${ocr_url:-}"
  fi
fi

(( failed == 0 )) || die "pre-checks failed; fix them and run again"

# ---------------------------------------------------------------------------------------------
if [[ ( "$kind" == java || "$kind" == docker ) && $scan == 1 ]]; then
  step "2. Build and scan main (${main_sha:0:7}) locally"
  command -v grype >/dev/null 2>&1 || die "grype not found: install it (https://github.com/anchore/grype) or use --no-scan"
  [[ -d "$dir/.git" ]] || die "no checkout at $dir (set CLINGROVE_*_DIR)"
  git -C "$dir" fetch --quiet origin main
  work="$(mktemp -d)"
  trap 'git -C "$dir" worktree remove --force "$work" >/dev/null 2>&1 || true' EXIT
  git -C "$dir" worktree add --quiet --detach "$work" "$main_sha"
  if [[ "$kind" == java ]]; then
    ( cd "$work" && ./gradlew check bootJar -Pversion="$version" --no-daemon -q )
  fi
  for i in "${!images[@]}"; do
    local_image="${images[$i]}:$version-local"
    if [[ "$kind" == docker ]]; then
      docker build --pull -q -f "$work/${dockerfiles[$i]}" -t "$local_image" "$work" >/dev/null
    else
      docker build --pull -q -t "$local_image" "$work" >/dev/null
    fi
    ok "built $local_image"
    # grype reads .grype.yaml (accepted findings) from the current directory, as in the release run.
    ( cd "$work" && grype "$local_image" --fail-on critical -q ) \
      || die "critical findings in $local_image: bump the base image or add pinned .grype.yaml entries in a PR, then release"
    ok "no critical findings in $local_image"
  done
else
  step "2. Scan: skipped"
fi

if (( dry_run )); then
  printf '\nDry run: all checks passed, nothing was created. Release with:\n  %s %s %s\n' "$0" "$service" "$version"
  exit 0
fi

# ---------------------------------------------------------------------------------------------
step "3. Tag and release"
cmd=(gh release create "$tag" -R "$gh_repo" --target "$main_sha" --title "$version" --generate-notes)
echo "  commit:  $main_sha"
echo "  command: ${cmd[*]}"
read -r -p "  Type $tag to create the release: " answer
[[ "$answer" == "$tag" ]] || die "not confirmed; nothing was created"
"${cmd[@]}"
ok "released $tag"

# ---------------------------------------------------------------------------------------------
step "4. Watch the release run"
run_id=""
for _ in $(seq 1 30); do
  run_id="$(gh run list -R "$gh_repo" --workflow release.yml --limit 10 --json databaseId,headBranch \
            --jq "map(select(.headBranch == \"$tag\"))[0].databaseId // empty")"
  [[ -n "$run_id" ]] && break
  sleep 5
done
[[ -n "$run_id" ]] || die "no release run for $tag after 150 s: check https://github.com/$gh_repo/actions"
run_url="https://github.com/$gh_repo/actions/runs/$run_id"
echo "  $run_url"
if ! gh run watch "$run_id" -R "$gh_repo" --exit-status --interval 15; then
  gh run view "$run_id" -R "$gh_repo" --log-failed | tail -n 60 || true
  die "release run failed. Never move or reuse $tag: fix it in a PR and release the next version"
fi
ok "release run is green"

# ---------------------------------------------------------------------------------------------
step "5. Verify the images"
digests=()
for image in "${images[@]}"; do
  if digest="$(docker buildx imagetools inspect "$image:$version" --format '{{json .Manifest.Digest}}' 2>/dev/null)"; then
    digest="${digest//\"/}"
    ok "$image:$version $digest"
    digests+=("$image:$version@$digest")
  else
    fail "$image:$version not found (private package? docker login ghcr.io, or gh auth refresh -s read:packages)"
  fi
done

step "Report (paste into the task's Notes)"
echo "  commit:  $main_sha"
echo "  run:     $run_url"
for d in "${digests[@]}"; do echo "  image:   $d"; done
(( failed == 0 )) || die "some images could not be verified"
