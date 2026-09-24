#!/usr/bin/env bash
# Phase 1: network.
set -euo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

section "1.1 Plan d'adressage"
plan="$REPO_ROOT/docs/ip-plan.md"
tasks="$REPO_ROOT/TASKS.md"
assert_file_nonempty "docs/ip-plan.md exists" "$plan"
assert_cmd "plan defines internal network 10.10.10.0/24" grep -qF '10.10.10.0/24' "$plan"
assert_cmd "plan defines gateway 10.10.10.1" grep -qF '10.10.10.1`' "$plan"

# Every CTID cited in TASKS.md ("CTID 101", "CTID 111-113") must have a row
# "| <ctid> | `<hostname>` | 10.10.10.<ctid> |" in the plan.
mapfile -t ctids < <(grep -oE 'CTID [0-9]{3}(-[0-9]{3})?' "$tasks" | awk '{print $2}' | while IFS=- read -r a b; do
  seq "$a" "${b:-$a}"
done | sort -un)
(( ${#ctids[@]} > 0 )) || fail "no CTID found in TASKS.md"
for id in "${ctids[@]}"; do
  assert_cmd "CTID $id listed with IP 10.10.10.$id" grep -qE "^\| $id \| \`[a-z0-9-]+\` \| 10\.10\.10\.$id \|" "$plan"
done

# Every hostname cited in TASKS.md ("dns-01", "corp-web-01..03", "shop-db-master").
# shellcheck disable=SC2016 # literal backticks, not a command substitution
mapfile -t hosts < <(grep -oE '`[a-z]+(-[a-z]+)*-([0-9]{2}(\.\.[0-9]{2})?|master|slave)`' "$tasks" | tr -d '`' | while read -r h; do
  if [[ "$h" =~ ^(.+)-([0-9]{2})\.\.([0-9]{2})$ ]]; then
    for n in $(seq -w "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"); do echo "${BASH_REMATCH[1]}-$n"; done
  else
    echo "$h"
  fi
done | sort -u)
for h in "${hosts[@]}"; do
  assert_cmd "hostname $h listed" grep -qE "^\| [0-9]{3} \| \`$h\` \|" "$plan"
done

assert_cmd "plan lists exposed host ports" grep -q "Ports exposés sur le host" "$plan"
assert_cmd "VIP 10.10.10.110 documented" grep -qF '10.10.10.110' "$plan"

summary
