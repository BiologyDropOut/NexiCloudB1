#!/usr/bin/env bash
# Common test helpers. Source this file from tests/phase-XX.sh.
# Each helper prints [PASS]/[FAIL] and updates the global FAILURES counter.

FAILURES=${FAILURES:-0}
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export REPO_ROOT

if [[ -t 1 ]]; then
  _GREEN=$'\e[32m'; _RED=$'\e[31m'; _BOLD=$'\e[1m'; _RESET=$'\e[0m'
else
  _GREEN=""; _RED=""; _BOLD=""; _RESET=""
fi

log()     { printf '%s\n' "$*"; }
section() { printf '\n%s== %s ==%s\n' "$_BOLD" "$*" "$_RESET"; }
pass()    { printf '%s[PASS]%s %s\n' "$_GREEN" "$_RESET" "$*"; }
fail()    { printf '%s[FAIL]%s %s\n' "$_RED" "$_RESET" "$*"; FAILURES=$((FAILURES + 1)); }

# assert_cmd "description" command [args...]
# Passes if the command exits 0. Output is discarded.
assert_cmd() {
  local desc=$1; shift
  if "$@" >/dev/null 2>&1; then pass "$desc"; else fail "$desc"; fi
}

# assert_http "description" url expected_code [extra curl args...]
assert_http() {
  local desc=$1 url=$2 expected=$3; shift 3
  local code
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$@" "$url" || true)
  if [[ "$code" == "$expected" ]]; then
    pass "$desc (HTTP $code)"
  else
    fail "$desc (expected HTTP $expected, got ${code:-none})"
  fi
}

# assert_file_nonempty "description" path
assert_file_nonempty() {
  local desc=$1 path=$2
  if [[ -s "$path" ]]; then pass "$desc"; else fail "$desc ($path missing or empty)"; fi
}

# summary: print result and exit with non-zero status if any check failed.
summary() {
  if (( FAILURES == 0 )); then
    printf '\n%s%sAll checks passed%s\n' "$_BOLD" "$_GREEN" "$_RESET"
    exit 0
  fi
  printf '\n%s%s%d check(s) failed%s\n' "$_BOLD" "$_RED" "$FAILURES" "$_RESET"
  exit 1
}
