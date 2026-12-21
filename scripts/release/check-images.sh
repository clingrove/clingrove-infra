#!/usr/bin/env bash
# Check that the released images of every Clingrove service are in GHCR, so the VPS can pull them.
# Read only: creates, changes and pushes nothing.
#
#   scripts/release/check-images.sh [service=version ...] [--env]
#
#   (no args)        check the latest GitHub Release of each repo (else its highest vX.Y.Z tag)
#   tenant-admin=0.1.1 web=0.1.0
#                    check these versions instead (others: latest release)
#   --env            also print the image lines for the infra .env (pinned by digest)
#
# For each service: the release tag, its release run, and each image with its digest.
# Exit code 1 if anything is missing.
#
# Tools: gh (logged in) and docker (buildx). Private packages need read access:
# gh auth refresh -s read:packages, or docker login ghcr.io.
set -uo pipefail

ORG=clingrove
services=(tenant-admin patient gateway ocr web keycloak)

usage() { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

declare -A wanted=()
print_env=0
for arg in "$@"; do
  case "$arg" in
    --env) print_env=1 ;;
    -h|--help) usage 0 ;;
    *=*)
      name="${arg%%=*}" ver="${arg#*=}"
      [[ " ${services[*]} " == *" $name "* ]] || { echo "unknown service: $name" >&2; usage 1; }
      [[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version must be X.Y.Z, got '$ver'" >&2; exit 1; }
      wanted[$name]="$ver" ;;
    *) echo "unknown argument: $arg" >&2; usage 1 ;;
  esac
done

for tool in gh docker; do
  command -v "$tool" >/dev/null 2>&1 || { echo "$tool not found" >&2; exit 1; }
done
gh auth status >/dev/null 2>&1 || { echo "gh is not logged in: run gh auth login" >&2; exit 1; }

repo_of() {
  case "$1" in
    gateway) echo clingrove-api-gateway ;;
    *)       echo "clingrove-$1" ;;
  esac
}

images_of() {   # image names without tag
  case "$1" in
    web)      echo "ghcr.io/$ORG/clingrove-web-clinic ghcr.io/$ORG/clingrove-web-platform ghcr.io/$ORG/clingrove-web-intake" ;;
    keycloak) echo "ghcr.io/$ORG/clingrove-keycloak ghcr.io/$ORG/clingrove-keycloak-config" ;;
    *)        echo "ghcr.io/$ORG/$(repo_of "$1")" ;;
  esac
}

# Variable in the infra .env / Makefile for an image, empty if there is none yet.
env_var_of() {
  case "$1" in
    */clingrove-tenant-admin)   echo TENANT_ADMIN_IMAGE ;;
    */clingrove-patient)        echo PATIENT_IMAGE ;;
    */clingrove-ocr)            echo OCR_IMAGE ;;
    */clingrove-web-clinic)     echo WEB_CLINIC_IMAGE ;;
    */clingrove-web-platform)   echo WEB_PLATFORM_IMAGE ;;
    *) echo "" ;;
  esac
}

missing=0
env_lines=()
ok()   { printf '  ok    %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; missing=1; }
info() { printf '        %s\n' "$1"; }

for service in "${services[@]}"; do
  repo="$(repo_of "$service")"
  gh_repo="$ORG/$repo"

  if [[ -n "${wanted[$service]:-}" ]]; then
    tag="v${wanted[$service]}"
  else
    tag="$(gh release view -R "$gh_repo" --json tagName --jq .tagName 2>/dev/null || true)"
    # A tag pushed with git push (no GitHub Release page): take the highest vX.Y.Z tag.
    if [[ -z "$tag" ]]; then
      tag="$(gh api "repos/$gh_repo/tags?per_page=100" --jq '.[].name' 2>/dev/null \
             | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -n 1 || true)"
    fi
  fi
  printf '\n== %s (%s)\n' "$service" "${tag:-no release}"

  if [[ -z "$tag" ]]; then
    fail "no release tag yet: release it with scripts/release/release.sh $service <version>"
    continue
  fi
  version="${tag#v}"

  if sha="$(gh api "repos/$gh_repo/git/ref/tags/$tag" --jq .object.sha 2>/dev/null)"; then
    ok "tag $tag on ${sha:0:7}"
  else
    fail "tag $tag does not exist"
    continue
  fi

  images="$(images_of "$service")"

  run="$(gh run list -R "$gh_repo" --workflow release.yml --limit 20 --json headBranch,status,conclusion,url \
         --jq "map(select(.headBranch == \"$tag\"))[0] | \"\(.status) \(if (.conclusion // \"\") == \"\" then \"-\" else .conclusion end) \(.url)\"" 2>/dev/null || true)"
  read -r run_status run_conclusion run_url <<<"$run"
  if [[ -z "$run" || "$run_status" == null ]]; then
    fail "no release run for $tag"
  elif [[ "$run_status" != completed ]]; then
    fail "release run is still '$run_status': $run_url"
  elif [[ "$run_conclusion" != success ]]; then
    fail "release run is '$run_conclusion': $run_url"
  else
    ok "release run is green"
  fi

  for image in $images; do
    if digest="$(docker buildx imagetools inspect "$image:$version" --format '{{json .Manifest.Digest}}' 2>/dev/null)"; then
      digest="${digest//\"/}"
      ok "$image:$version"
      info "$digest"
      var="$(env_var_of "$image")"
      if [[ -n "$var" ]]; then
        env_lines+=("$var=$image:$version@$digest")
      else
        env_lines+=("# no variable yet for $image: $image:$version@$digest")
      fi
    else
      fail "$image:$version not found (or no read access: gh auth refresh -s read:packages)"
    fi
  done
done

if (( print_env )) && (( ${#env_lines[@]} )); then
  printf '\n== Lines for the infra .env\n'
  printf '%s\n' "${env_lines[@]}"
fi

if (( missing )); then
  printf '\nNOT READY: something above is missing.\n'
  exit 1
fi
printf '\nREADY: all images are in GHCR.\n'
