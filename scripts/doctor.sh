#!/usr/bin/env bash
# Check the local prerequisites for the dev stack (CLG-84) and print fixes.
# Tools: docker, docker compose v2, make, openssl, jq, curl.
# Ports on 127.0.0.1: 5432 5672 15672 8180 3000 must be free or used by this stack.
# Exit code 1 if any check fails.
set -uo pipefail

cd "$(dirname "$0")/.."

project=clingrove
ports="5432 5672 15672 8180 3000"
failed=0

ok()   { printf '  ok    %s\n' "$1"; }
fail() { printf '  FAIL  %s\n        fix: %s\n' "$1" "$2"; failed=1; }

echo "tools:"

if command -v docker >/dev/null 2>&1; then
  ok "docker ($(docker --version 2>/dev/null | head -n1))"
  if docker info >/dev/null 2>&1; then
    ok "docker daemon is running"
  else
    fail "docker daemon is not reachable" "start Docker Desktop (or the docker service) and retry"
  fi
else
  fail "docker not found" "install Docker: https://docs.docker.com/get-docker/"
fi

if docker compose version >/dev/null 2>&1; then
  v=$(docker compose version --short 2>/dev/null)
  case "$v" in
    v2*|2*|v3*|3*) ok "docker compose $v" ;;
    *) fail "docker compose $v is not v2" "update Docker / the compose plugin to Compose v2" ;;
  esac
else
  fail "docker compose v2 not found" "install the compose plugin: https://docs.docker.com/compose/install/"
fi

check_tool() {
  local name=$1 fix=$2
  if command -v "$name" >/dev/null 2>&1; then
    ok "$name"
  else
    fail "$name not found" "$fix"
  fi
}

check_tool make    "install make (macOS: xcode-select --install; Debian/Ubuntu: apt install make; Windows: choco install make)"
check_tool openssl "install openssl (macOS: brew install openssl; Debian/Ubuntu: apt install openssl; Windows: ships with Git for Windows)"
check_tool jq      "install jq (macOS: brew install jq; Debian/Ubuntu: apt install jq; Windows: winget install jqlang.jq)"
check_tool curl    "install curl (macOS: brew install curl; Debian/Ubuntu: apt install curl; Windows: ships with Windows 10+)"

echo "ports (127.0.0.1):"

# Host ports published by running containers of this compose project.
stack_ports=""
if docker info >/dev/null 2>&1; then
  stack_ports=$(docker ps --filter "label=com.docker.compose.project=$project" \
    --format '{{.Label "com.docker.compose.service"}} {{.Ports}}' 2>/dev/null)
fi

stack_service_for() {
  local port=$1
  printf '%s\n' "$stack_ports" | grep -E "(127\.0\.0\.1|0\.0\.0\.0|\[::\]|::):$port->" | awk '{print $1}' | head -n1
}

port_in_use() {
  (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null
}

for p in $ports; do
  svc=$(stack_service_for "$p")
  if [ -n "$svc" ]; then
    ok "$p used by this stack ($svc)"
  elif port_in_use "$p"; then
    fail "$p is used by another process" \
      "stop it (find it with: lsof -i :$p  or on Windows: netstat -ano | findstr :$p)"
  else
    ok "$p free"
  fi
done

if [ "$failed" -ne 0 ]; then
  echo "doctor: some checks failed (see fixes above)"
  exit 1
fi
echo "doctor: all checks passed"
