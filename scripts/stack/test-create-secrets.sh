#!/usr/bin/env bash
# Tests of scripts/stack/create-secrets.sh, scripts/stack/restore-secrets.sh (CLG-255) and the
# shared secret code (CLG-254).
#
#   scripts/stack/test-create-secrets.sh           # offline: no Swarm, no age (make secrets-test, make ci)
#   scripts/stack/test-create-secrets.sh --swarm   # offline + Swarm tests with env test (make secrets-test-swarm)
#
# Offline: manifest parsing (:key32, :dev), value formats, make init still creates the :dev
# names (in a copy of the repo files), render-rabbitmq-definitions.sh --secrets-dir/--out-dir,
# and every create-secrets.sh and restore-secrets.sh stop case that comes before age and Docker.
# --swarm (needs age and a single-node Swarm manager on this machine): refuses to run while
# the local stack is running or a clingrove.env=test secret exists. Uses a throwaway age key
# pair in a temporary folder outside the repo. Checks the stop cases (each exits 1 and creates
# nothing), a full run, a second run, a partial run, a failure and an interrupt in the middle,
# and that no plain-text value is left on disk. Restore: create, remove, restore, comparing
# the sha256 of every value as mounted in a container (postgres:18.7 job) before and after;
# only some missing; wrong environment, wrong key, damaged copy, copy without environment,
# conflicting copies, mismatched rabbitmq_definitions, an interrupt in the middle. Removes only
# secrets with the label clingrove.env=test afterwards. Values and checksums are never printed.
set -euo pipefail

cd "$(dirname "$0")/../.."
# shellcheck source=scripts/stack/lib.sh
. scripts/stack/lib.sh

swarm=false
case "${1:-}" in
  "") ;;
  --swarm) swarm=true ;;
  -h|--help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "unknown argument: $1" >&2; exit 1 ;;
esac

failed=0
pass() { echo "secrets-test: PASS $*"; }
fail() { echo "secrets-test: FAIL $*" >&2; failed=1; }
check() { # <name> <command...>: PASS when the command succeeds
  local name=$1
  shift
  if "$@"; then pass "$name"; else fail "$name"; [ ! -s "$T/out" ] || echo "  last output: $(tail -n 1 "$T/out" | cut -c1-300)" >&2; fi
}
size() { local n; n=$(wc -c <"$1"); echo $((n)); }

T=$(mktemp -d)
cleanup() {
  rm -rf "$T"
  if "$swarm" && [ -n "${SWARM_READY:-}" ]; then remove_test_secrets; fi
}
trap cleanup EXIT

cs=(bash scripts/stack/create-secrets.sh)

# expect_fail <name> <pattern> <command...>: exit 1 and output matching the pattern.
expect_fail() {
  local name=$1 pattern=$2 code=0
  shift 2
  "$@" </dev/null >"$T/out" 2>&1 || code=$?
  if [ "$code" -eq 1 ] && grep -qE -- "$pattern" "$T/out"; then
    pass "$name"
  else
    fail "$name (exit $code: $(tail -n 2 "$T/out" | tr '\n' ' '))"
  fi
}

# --- Offline ------------------------------------------------------------------------------

entries=$(secrets_manifest_list secrets.manifest)
check "manifest: kc_dev_user_password is :dev" grep -qx 'kc_dev_user_password password dev' <<<"$entries"
check "manifest: no other name is :dev" [ "$(awk '$3 == "dev" {print $1}' <<<"$entries")" = kc_dev_user_password ]
check "manifest: :key32 parsed" grep -qx 'patient_field_key key32 all' <<<"$entries"
printf 'a_b\nx:key32:dev\r\n# c\n\ny:dev:key32\n' >"$T/m1"
check "manifest: suffixes combine, comments and CR skipped" \
  [ "$(secrets_manifest_list "$T/m1" | paste -sd ' ' -)" = "a_b password all x key32 dev y key32 dev" ]
printf 'bad:foo\n' >"$T/m2"
check "manifest: unknown suffix fails" eval '! (secrets_manifest_list "$T/m2") >/dev/null 2>&1'
printf 'Bad\n' >"$T/m3"
check "manifest: invalid name fails" eval '! (secrets_manifest_list "$T/m3") >/dev/null 2>&1'

ok=true
for i in 1 2 3 4 5 6 7 8 9 10; do
  secrets_gen_value password >"$T/p$i"
  [ "$(size "$T/p$i")" -eq 32 ] && ! grep -q '[^A-Za-z0-9]' "$T/p$i" || ok=false
  secrets_gen_value key32 >"$T/k$i"
  [ "$(size "$T/k$i")" -eq 44 ] && [ "$(openssl base64 -d -A <"$T/k$i" | wc -c)" -eq 32 ] || ok=false
done
check "values: 32 letters and digits, key32 = 32 bytes base64, no trailing newline" "$ok"
check "values: two passwords differ" eval '! cmp -s "$T/p1" "$T/p2"'

mkdir -p "$T/repo/scripts"
cp scripts/init-secrets.sh scripts/secrets-lib.sh "$T/repo/scripts/"
cp secrets.manifest "$T/repo/"
sh "$T/repo/scripts/init-secrets.sh" >"$T/init1"
ok=true
while read -r name kind scope; do
  want=32
  [ "$kind" = key32 ] && want=44
  [ -f "$T/repo/secrets/$name" ] && [ "$(size "$T/repo/secrets/$name")" -eq "$want" ] || ok=false
done <<<"$entries"
check "make init: creates every name, :dev included, in its format" "$ok"
check "make init: no file name with a suffix" [ -z "$(ls "$T/repo/secrets" | grep ':' || true)" ]
sh "$T/repo/scripts/init-secrets.sh" >"$T/init2"
check "make init: second run keeps every file" [ "$(grep -c '^kept ' "$T/init2")" -eq "$(wc -l <<<"$entries")" ]

mapfile -t keys < <(tr -d '\r' <db/services.txt | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | grep -vE '^(#|$)')
mkdir "$T/mq" "$T/mqout"
for name in mq_admin "${keys[@]/#/mq_}"; do secrets_gen_value password >"$T/mq/$name"; done
if bash scripts/render-rabbitmq-definitions.sh --secrets-dir "$T/mq" --out-dir "$T/mqout" >/dev/null &&
  jq -e --argjson n $((${#keys[@]} + 1)) '.users | length == $n' "$T/mqout/rabbitmq-definitions.json" >/dev/null; then
  pass "render-rabbitmq-definitions.sh --secrets-dir --out-dir"
else
  fail "render-rabbitmq-definitions.sh --secrets-dir --out-dir"
fi
expect_fail "render: unknown argument" "unknown argument" bash scripts/render-rabbitmq-definitions.sh --nope

R0=$(printf 'age1%058d' 0) # valid format only, not a key
expect_fail "stop: no arguments" "give the environment" "${cs[@]}"
expect_fail "stop: unknown environment" "unknown argument: dev" "${cs[@]}" dev --recipient "$R0" --out "$T"
expect_fail "stop: no --recipient" "--recipient <age public key> is required" "${cs[@]}" test --out "$T"
expect_fail "stop: no --out" "--out <folder> is required" "${cs[@]}" test --recipient "$R0"
expect_fail "stop: invalid recipient" "not an age public key" "${cs[@]}" test --recipient age1nope --out "$T"
expect_fail "stop: --out does not exist" "not an existing folder" "${cs[@]}" test --recipient "$R0" --out "$T/none"
expect_fail "stop: --out inside the repo" "inside this repo" "${cs[@]}" test --recipient "$R0" --out scripts
grep -v '^grafana_admin$' secrets.manifest >"$T/m-missing"
expect_fail "stop: stack secret not in the manifest" "grafana_admin is not in" \
  env CLINGROVE_SECRETS_MANIFEST="$T/m-missing" "${cs[@]}" test --recipient "$R0" --out "$T"
sed 's/^grafana_admin$/grafana_admin:dev/' secrets.manifest >"$T/m-dev"
expect_fail "stop: stack secret marked :dev" "grafana_admin is marked :dev" \
  env CLINGROVE_SECRETS_MANIFEST="$T/m-dev" "${cs[@]}" test --recipient "$R0" --out "$T"

rs=(bash scripts/stack/restore-secrets.sh)
: >"$T/id.txt"
: >"$T/c.age"
expect_fail "restore stop: no arguments" "give the environment" "${rs[@]}"
expect_fail "restore stop: unknown environment" "unknown argument: dev" "${rs[@]}" dev --identity "$T/id.txt" --from "$T/c.age"
expect_fail "restore stop: no --identity" "--identity <age private key file> is required" "${rs[@]}" test --from "$T/c.age"
expect_fail "restore stop: no --from" "--from <file.age> is required" "${rs[@]}" test --identity "$T/id.txt"
expect_fail "restore stop: identity does not exist" "is not a readable file" "${rs[@]}" test --identity "$T/none" --from "$T/c.age"
expect_fail "restore stop: identity inside the repo" "inside this repo" "${rs[@]}" test --identity secrets.manifest --from "$T/c.age"
expect_fail "restore stop: --from does not exist" "--from $T/none is not a readable" "${rs[@]}" test --identity "$T/id.txt" --from "$T/none"
expect_fail "restore stop: --from is empty" "is not a readable, non-empty file" "${rs[@]}" test --identity "$T/id.txt" --from "$T/c.age"
expect_fail "restore stop: stack secret not in the manifest" "grafana_admin is not in" \
  env CLINGROVE_SECRETS_MANIFEST="$T/m-missing" "${rs[@]}" test --identity "$T/id.txt" --from "$T/c.age"

if ! "$swarm"; then
  [ "$failed" -eq 0 ] || { echo "secrets-test: some checks failed" >&2; exit 1; }
  echo "secrets-test: all offline checks passed"
  exit 0
fi

# --- Swarm (env test) ---------------------------------------------------------------------

die() { echo "secrets-test: STOP $*" >&2; exit 1; }
command -v age >/dev/null 2>&1 && command -v age-keygen >/dev/null 2>&1 || die "age and age-keygen are not on PATH"
[ "$(docker info --format '{{.Swarm.LocalNodeState}} {{.Swarm.ControlAvailable}}' | tr -d '\r')" = "active true" ] ||
  die "this Docker is not a Swarm manager"
if [ -n "$(docker ps -q --filter "label=com.docker.stack.namespace=$STACK_NAME")" ] ||
  [ -n "$(docker ps -q --filter label=com.docker.compose.project=clingrove)" ]; then
  die "the local stack (or the dev stack) is running; stop it yourself first, then run again"
fi
# The test label as a docker --filter value (one place; quoted where used).
test_filter=label=clingrove.env=test
[ -z "$(docker secret ls -q --filter "$test_filter")" ] ||
  die "secrets with the label clingrove.env=test exist already; remove them first"

names=()
while read -r name kind scope; do [ "$scope" = all ] && names+=("$name"); done <<<"$entries"
names+=(rabbitmq_definitions)
for name in "${names[@]}"; do
  ! docker secret inspect "$name" >/dev/null 2>&1 || die "Docker secret $name exists (not labelled test); use a Swarm without the stack's secrets"
done

remove_test_secrets() {
  local ids
  ids=$(docker secret ls -q --filter "$test_filter" | tr -d '\r')
  [ -z "$ids" ] || docker secret rm $ids >/dev/null
}
SWARM_READY=1

mkdir "$T/keys" "$T/copies" "$T/fakedocker" "$T/fakeage"
(umask 077 && age-keygen -o "$T/keys/key.txt" 2>/dev/null)
R=$(age-keygen -y "$T/keys/key.txt" | tr -d '\r')
OUT=$T/copies

snapshot() { docker secret ls --format '{{.ID}} {{.Name}}' | tr -d '\r' | sort; }
copies() { ls "$OUT" | sort; }
leftovers() { ls -d /dev/shm/clingrove-secrets.* "${TMPDIR:-/tmp}"/clingrove-secrets.* 2>/dev/null || true; }
test_names() { docker secret ls --filter "$test_filter" --format '{{.Name}}' | tr -d '\r' | sort; }
sorted() { printf '%s\n' "$@" | sort; }

# run_cs <stdin text> <args...>: create-secrets.sh, output in $T/out, exit code in $code.
run_cs() {
  local input=$1
  shift
  code=0
  printf '%s\n' "$input" | "$@" >"$T/out" 2>&1 || code=$?
}

# stop_case <name> <pattern> <stdin text> <command...>: exit 1, pattern in the output, no
# secret created or removed, no new encrypted copy, no work folder left.
stop_case() {
  local name=$1 pattern=$2 input=$3 before cbefore
  shift 3
  before=$(snapshot)
  cbefore=$(copies)
  run_cs "$input" "$@"
  if [ "$code" -eq 1 ] && grep -qE -- "$pattern" "$T/out" && [ "$before" = "$(snapshot)" ] &&
    [ "$cbefore" = "$(copies)" ] && [ -z "$(leftovers)" ]; then
    pass "$name"
  else
    fail "$name (exit $code: $(tail -n 2 "$T/out" | tr '\n' ' '))"
  fi
}

real_docker=$(command -v docker)
real_age=$(command -v age)
cat >"$T/fakedocker/docker" <<EOF
#!/usr/bin/env bash
# Test double: fails, or sends SIGINT to the script, at docker secret create \$FAKE_CREATE_NAME.
if [ "\${1:-}" = secret ] && [ "\${2:-}" = create ] && [ -n "\${FAKE_CREATE_NAME:-}" ]; then
  for a in "\$@"; do
    if [ "\$a" = "\$FAKE_CREATE_NAME" ]; then
      cat >/dev/null
      [ "\${FAKE_CREATE_MODE:-fail}" = interrupt ] && kill -INT "\$PPID"
      echo "fake docker: secret create \$a refused" >&2
      exit 1
    fi
  done
fi
exec "$real_docker" "\$@"
EOF
cat >"$T/fakeage/age" <<EOF
#!/usr/bin/env bash
# Test double: lets the recipient check (5 bytes) through, fails on the real encryption
# after writing a few bytes. Keeps nothing it reads.
n=\$(wc -c)
if [ "\$n" -le 5 ]; then printf check | "$real_age" "\$@"; exit; fi
printf partial
exit 1
EOF
chmod +x "$T/fakedocker/docker" "$T/fakeage/age"

args=(test --recipient "$R" --out "$OUT")

stop_case "stop: wrong environment typed" "you typed 'staging'" staging "${cs[@]}" "${args[@]}"
stop_case "stop: nothing typed" "you typed ''" "" "${cs[@]}" "${args[@]}"
stop_case "stop: --out inside the repo" "inside this repo" test "${cs[@]}" test --recipient "$R" --out docs
stop_case "stop: age rejects the recipient" "not an age public key|does not accept" test "${cs[@]}" test --recipient "${R%?}q" --out "$OUT"
stop_case "stop: encrypted copy fails" "could not write the encrypted copy" test env PATH="$T/fakeage:$PATH" "${cs[@]}" "${args[@]}"
now=$(date -u +%s)
for s in $(seq 0 60); do : >"$OUT/clingrove-secrets-test-$(date -u -d "@$((now + s))" +%Y%m%dT%H%M%SZ).age"; done
stop_case "stop: never overwrites an encrypted copy" "already exists; not overwritten" test "${cs[@]}" "${args[@]}"
check "existing copies untouched" [ -z "$(find "$OUT" -type f -size +0c)" ]
rm -f "$OUT"/*

before=$(snapshot)
run_cs "" "${cs[@]}" "${args[@]}" --dry-run
if [ "$code" -eq 0 ] && grep -q "to create (${#names[@]} of ${#names[@]})" "$T/out" && grep -q "dry run: nothing created" "$T/out" &&
  [ "$before" = "$(snapshot)" ] && [ -z "$(copies)" ]; then
  pass "--dry-run: names only, nothing created"
else
  fail "--dry-run (exit $code)"
fi

# Full run.
run_cs test "${cs[@]}" "${args[@]}"
check "full run: exit 0" [ "$code" -eq 0 ]
check "full run: every manifest name (not :dev) and rabbitmq_definitions exists with label test" \
  [ "$(test_names)" = "$(sorted "${names[@]}")" ]
ok=true
while read -r name; do
  [ "$(docker secret inspect --format '{{index .Spec.Labels "clingrove.env"}}' "$name" 2>/dev/null | tr -d '\r')" = test ] || ok=false
done < <(stack_secret_names)
check "full run: every secret of stack.yml exists with label test" "$ok"
check "full run: kc_dev_user_password not created" eval '! docker secret inspect kc_dev_user_password >/dev/null 2>&1'
check "full run: no plain-text work folder left" [ -z "$(leftovers)" ]
check "full run: one encrypted copy" [ "$(copies | wc -l)" -eq 1 ]
copy="$OUT/$(copies | head -n 1)"
[ -f "$copy" ] || die "no encrypted copy after the full run; see the FAIL lines above"
check "full run: output names the copy" grep -qF "encrypted copy: $copy" "$T/out"

(umask 077 && mkdir "$T/dec")
age -d -i "$T/keys/key.txt" "$copy" >"$T/dec.tar"
check "copy: holds exactly the created names and clingrove.env, no folder, no ./" \
  [ "$(tar -tf "$T/dec.tar" | tr -d '\r' | sort)" = "$(sorted "${names[@]}" clingrove.env)" ]
tar -C "$T/dec" -xf "$T/dec.tar"
check "copy: clingrove.env states the environment" [ "$(cat "$T/dec/clingrove.env")" = test ]
rm -f "$T/dec.tar"
ok=true
for name in "${names[@]}"; do
  [ "$name" = rabbitmq_definitions ] && continue
  want=32
  grep -qx "$name key32 all" <<<"$entries" && want=44
  [ "$(size "$T/dec/$name")" -eq "$want" ] || ok=false
done
check "copy: every value in its format, no trailing newline" "$ok"
check "copy: the documented command prints one password" \
  [ "$(age -d -i "$T/keys/key.txt" "$copy" | tar -xO grafana_admin | wc -c)" -eq 32 ]
same=0
compared=0
for name in "${names[@]}"; do
  [ -f "secrets/$name" ] || continue
  compared=$((compared + 1))
  ! cmp -s "$T/dec/$name" "secrets/$name" || same=$((same + 1))
done
check "copy: no value equals its file in secrets/ ($compared compared)" [ "$same" -eq 0 ]
h=$(jq -r '.users[] | select(.name == "clingrove_admin") | .password_hash' "$T/dec/rabbitmq_definitions")
printf '%s' "$h" | openssl base64 -d -A >"$T/hash.bin"
if { head -c 4 "$T/hash.bin"; cat "$T/dec/mq_admin"; } | openssl dgst -sha256 -binary | cmp -s - <(tail -c +5 "$T/hash.bin"); then
  pass "copy: rabbitmq_definitions was rendered from the new mq_* values"
else
  fail "copy: rabbitmq_definitions does not match the new mq_admin"
fi
rm -rf "$T/dec" "$T/hash.bin"

# Second run.
before=$(snapshot)
run_cs test "${cs[@]}" "${args[@]}"
check "second run: exit 0, nothing to do, nothing changed" \
  eval '[ "$code" -eq 0 ] && grep -q "nothing to do" "$T/out" && [ "$before" = "$(snapshot)" ] && [ "$(copies | wc -l)" -eq 1 ]'

stop_case "stop: secrets with another label (run as staging)" "without the label clingrove.env=staging" staging \
  "${cs[@]}" staging --recipient "$R" --out "$OUT"

# Partial run: one non-mq secret missing.
docker secret rm grafana_admin >/dev/null
run_cs test "${cs[@]}" "${args[@]}"
newest="$OUT/$(copies | tail -n 1)"
check "partial run: creates only the missing secret" \
  eval '[ "$code" -eq 0 ] && [ "$(test_names)" = "$(sorted "${names[@]}")" ] && [ "$(copies | wc -l)" -eq 2 ]'
check "partial run: its copy holds only that secret (and clingrove.env)" \
  [ "$(age -d -i "$T/keys/key.txt" "$newest" | tar -tf - | tr -d '\r' | sort)" = "$(sorted clingrove.env grafana_admin)" ]

docker secret rm mq_patient >/dev/null
stop_case "stop: an mq_* is missing" "missing: mq_patient" test "${cs[@]}" "${args[@]}"
docker secret rm rabbitmq_definitions >/dev/null
stop_case "stop: rabbitmq_definitions is missing" "missing: mq_patient rabbitmq_definitions" test "${cs[@]}" "${args[@]}"

# Failure in the middle of docker secret create.
remove_test_secrets
third=${names[2]}
run_cs test env PATH="$T/fakedocker:$PATH" FAKE_CREATE_NAME="$third" "${cs[@]}" "${args[@]}"
check "create fails: exit 1, names the created secrets, keeps the copy" \
  eval '[ "$code" -eq 1 ] && grep -qF "created before the stop: ${names[0]} ${names[1]};" "$T/out" && grep -q "encrypted copy of all new values kept" "$T/out" && [ "$(copies | wc -l)" -eq 3 ]'
check "create fails: only the secrets before it exist" [ "$(test_names)" = "$(sorted "${names[0]}" "${names[1]}")" ]
check "create fails: no plain-text work folder left" [ -z "$(leftovers)" ]

# Interrupt (SIGINT, as Ctrl+C) in the middle of docker secret create.
remove_test_secrets
run_cs test env PATH="$T/fakedocker:$PATH" FAKE_CREATE_NAME="$third" FAKE_CREATE_MODE=interrupt "${cs[@]}" "${args[@]}"
check "interrupt: exit 1, says interrupted" eval '[ "$code" -eq 1 ] && grep -q "interrupted" "$T/out"'
check "interrupt: no plain-text work folder left" [ -z "$(leftovers)" ]

# --- Restore (CLG-255) --------------------------------------------------------------------

rs=(bash scripts/stack/restore-secrets.sh)
OUT2=$T/copies2
mkdir "$OUT2" "$T/craft"
(umask 077 && age-keygen -o "$T/keys/other.txt" 2>/dev/null)
copies2() { ls "$OUT2" | sort; }

# mounted_sums <file>: sha256 of every secret of stack.yml as a container sees it under
# /run/secrets, written to <file> (never printed). A one-shot Swarm job on postgres:18.7.
mounted_sums() {
  local svc=clingrove-secrets-test-sums name state i
  local args=()
  while read -r name; do args+=(--secret "$name"); done < <(stack_secret_names)
  docker service rm "$svc" >/dev/null 2>&1 || true
  MSYS_NO_PATHCONV=1 docker service create -d --name "$svc" --mode replicated-job --restart-condition none \
    --label clingrove.env=test "${args[@]}" postgres:18.7 sh -c 'cd /run/secrets && sha256sum *' >/dev/null
  state=
  for i in $(seq 1 60); do
    state=$(docker service ps --format '{{.CurrentState}}' "$svc" 2>/dev/null | tr -d '\r' | head -n 1)
    case "$state" in Complete*|Failed*|Rejected*) break ;; esac
    sleep 2
  done
  docker service logs --raw "$svc" 2>/dev/null | tr -d '\r' | grep -E '^[0-9a-f]{64}  ' | sort >"$1" || true
  docker service rm "$svc" >/dev/null
  case "$state" in Complete*) ;; *) echo "secrets-test: checksum job ended as '$state'" >&2 ;; esac
}

# craft <file> <env or ""> <name=source file>...: an encrypted copy made by hand for the stop cases.
craft() {
  local target=$1 env=$2 pair
  shift 2
  rm -rf "$T/craft"/*
  [ -z "$env" ] || printf '%s' "$env" >"$T/craft/clingrove.env"
  for pair in "$@"; do cp "${pair#*=}" "$T/craft/${pair%%=*}"; done
  (cd "$T/craft" && tar -cf - *) | age -r "$R" >"$target"
}

remove_test_secrets
run_cs test "${cs[@]}" test --recipient "$R" --out "$OUT2"
F="$OUT2/$(copies2 | head -n 1)"
[ "$code" -eq 0 ] && [ -f "$F" ] || die "restore tests: create-secrets.sh failed; see the FAIL lines above"
mounted_sums "$T/sums-before"
check "restore: checksums of every mounted secret of stack.yml taken" \
  [ "$(wc -l <"$T/sums-before")" -eq "$(stack_secret_names | wc -l)" ]

remove_test_secrets
run_cs test "${rs[@]}" test --identity "$T/keys/key.txt" --from "$F"
check "restore all: exit 0, every name created, nothing missing" \
  eval '[ "$code" -eq 0 ] && grep -q "created (${#names[@]}):" "$T/out" && grep -q "kept, not compared (0)" "$T/out" && grep -q "stack.yml still misses: none" "$T/out"'
check "restore all: every name exists with label test" [ "$(test_names)" = "$(sorted "${names[@]}")" ]
check "restore all: no plain-text work folder left" [ -z "$(leftovers)" ]
mounted_sums "$T/sums-after"
check "restore all: mounted values equal the ones before (sha256)" cmp -s "$T/sums-before" "$T/sums-after"

before=$(snapshot)
run_cs "" "${rs[@]}" test --identity "$T/keys/key.txt" --from "$F"
check "restore again: exit 0, nothing created, all kept, not compared" \
  eval '[ "$code" -eq 0 ] && grep -q "nothing to create" "$T/out" && grep -q "kept, not compared (${#names[@]})" "$T/out" && [ "$before" = "$(snapshot)" ]'

docker secret rm grafana_admin mq_patient patient_field_key >/dev/null
run_cs test "${rs[@]}" test --identity "$T/keys/key.txt" --from "$F"
check "restore some: creates only the missing ones, keeps the rest" \
  eval '[ "$code" -eq 0 ] && grep -q "created (3):" "$T/out" && grep -q "kept, not compared ($((${#names[@]} - 3)))" "$T/out" && [ "$(test_names)" = "$(sorted "${names[@]}")" ]'
mounted_sums "$T/sums-after"
check "restore some: mounted values equal the ones before (sha256)" cmp -s "$T/sums-before" "$T/sums-after"

docker secret rm grafana_admin >/dev/null
stop_case "restore stop: wrong environment" "is a copy of 'test', not 'staging'" staging \
  "${rs[@]}" staging --identity "$T/keys/key.txt" --from "$F"
stop_case "restore stop: wrong key" "cannot decrypt" test "${rs[@]}" test --identity "$T/keys/other.txt" --from "$F"
cp "$F" "$T/damaged.age"
printf 'X' | dd of="$T/damaged.age" bs=1 seek=$(($(size "$F") / 2)) conv=notrunc 2>/dev/null
stop_case "restore stop: damaged copy" "cannot decrypt" test "${rs[@]}" test --identity "$T/keys/key.txt" --from "$T/damaged.age"
head -c 200 "$F" >"$T/cut.age"
stop_case "restore stop: cut-off copy" "cannot decrypt" test "${rs[@]}" test --identity "$T/keys/key.txt" --from "$T/cut.age"

(umask 077 && mkdir "$T/decF")
age -d -i "$T/keys/key.txt" "$F" | tar -C "$T/decF" -xf -
secrets_gen_value password >"$T/decF/new_password"
craft "$T/noenv.age" "" grafana_admin="$T/decF/grafana_admin"
stop_case "restore stop: copy without environment" "does not state its environment" test \
  "${rs[@]}" test --identity "$T/keys/key.txt" --from "$T/noenv.age"
craft "$T/dev.age" test kc_dev_user_password="$T/decF/new_password"
stop_case "restore stop: name that is not a server secret" "not a server secret" test \
  "${rs[@]}" test --identity "$T/keys/key.txt" --from "$T/dev.age"
craft "$T/other.age" test grafana_admin="$T/decF/new_password"
stop_case "restore stop: two copies with different values for one name" "grafana_admin differs between" test \
  "${rs[@]}" test --identity "$T/keys/key.txt" --from "$F" --from "$T/other.age"
craft "$T/mq.age" test mq_admin="$T/decF/new_password" rabbitmq_definitions="$T/decF/rabbitmq_definitions"
stop_case "restore stop: rabbitmq_definitions from another run" "does not match mq_admin" test \
  "${rs[@]}" test --identity "$T/keys/key.txt" --from "$T/mq.age"
craft "$T/staging.age" staging grafana_admin="$T/decF/grafana_admin"
stop_case "restore stop: existing secrets with another label" "without the label clingrove.env=staging" staging \
  "${rs[@]}" staging --identity "$T/keys/key.txt" --from "$T/staging.age"
craft "$T/same.age" test grafana_admin="$T/decF/grafana_admin"
rm -rf "$T/decF"
run_cs test "${rs[@]}" test --identity "$T/keys/key.txt" --from "$F" --from "$T/same.age"
check "restore: two copies with the same value for a name are fine" \
  eval '[ "$code" -eq 0 ] && grep -q "created (1): grafana_admin$" "$T/out"'

remove_test_secrets
run_cs test env PATH="$T/fakedocker:$PATH" FAKE_CREATE_NAME="$third" FAKE_CREATE_MODE=interrupt \
  "${rs[@]}" test --identity "$T/keys/key.txt" --from "$F"
check "restore interrupted: exit 1, says interrupted, names the created ones" \
  eval '[ "$code" -eq 1 ] && grep -q "interrupted" "$T/out" && grep -qF "created before the stop: ${names[0]} ${names[1]} (run again" "$T/out"'
check "restore interrupted: only the secrets before it exist" [ "$(test_names)" = "$(sorted "${names[0]}" "${names[1]}")" ]
check "restore interrupted: no plain-text work folder left" [ -z "$(leftovers)" ]
run_cs test "${rs[@]}" test --identity "$T/keys/key.txt" --from "$F"
check "restore after the interrupt: creates the rest, keeps the two" \
  eval '[ "$code" -eq 0 ] && grep -q "created ($((${#names[@]} - 2))):" "$T/out" && grep -q "kept, not compared (2)" "$T/out"'
mounted_sums "$T/sums-after"
check "restore after the interrupt: mounted values equal the ones before (sha256)" cmp -s "$T/sums-before" "$T/sums-after"
check "restore: no plain-text value left outside the encrypted copies" [ -z "$(leftovers)" ]

remove_test_secrets
check "cleanup: no clingrove.env=test secret left" [ -z "$(test_names)" ]

[ "$failed" -eq 0 ] || { echo "secrets-test: some checks failed" >&2; exit 1; }
echo "secrets-test: all checks passed (offline and Swarm)"
