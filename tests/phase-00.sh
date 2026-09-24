#!/usr/bin/env bash
# Phase 0: initialisation.
set -euo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

section "0.1 Audit du node"
audit="$REPO_ROOT/docs/00-audit.md"
assert_file_nonempty "docs/00-audit.md exists" "$audit"
for heading in "Ressources relevées" "Estimation du budget" "Recommandations"; do
  assert_cmd "audit contains section '$heading'" grep -q "$heading" "$audit"
done
assert_cmd "audit gives a Git server recommendation" grep -Eq "Gitea|GitLab" "$audit"

section "0.2 Sauvegarde de la configuration du host"
backups="$REPO_ROOT/backups"
latest_if=$(find "$backups" -maxdepth 1 -name 'interfaces-*' | sort | tail -n1)
latest_ipt=$(find "$backups" -maxdepth 1 -name 'iptables-*.rules' | sort | tail -n1)
assert_file_nonempty "dated copy of /etc/network/interfaces" "${latest_if:-$backups/interfaces-missing}"
assert_file_nonempty "dated iptables-save dump" "${latest_ipt:-$backups/iptables-missing}"
assert_cmd "backups/ contents are ignored by git" git -C "$REPO_ROOT" check-ignore -q "${latest_ipt:-$backups/x}"

section "0.3 Outillage"
for tool in git gh ansible ansible-lint yamllint shellcheck jq pre-commit; do
  assert_cmd "$tool --version" "$tool" --version
done
assert_cmd "gitleaks version" gitleaks version

summary
