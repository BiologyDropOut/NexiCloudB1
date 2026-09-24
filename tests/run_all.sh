#!/usr/bin/env bash
# Full non-regression run: executes every tests/phase-XX.sh in order.
set -euo pipefail

cd "$(dirname "$0")"
failed=()
for script in phase-[0-9][0-9].sh; do
  [[ -e "$script" ]] || continue
  printf '\n##### %s #####\n' "$script"
  if ! "./$script"; then
    failed+=("$script")
  fi
done

if (( ${#failed[@]} == 0 )); then
  printf '\nrun_all: all phases passed\n'
  exit 0
fi
printf '\nrun_all: failed phases: %s\n' "${failed[*]}"
exit 1
