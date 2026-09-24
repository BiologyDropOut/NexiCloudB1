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

summary
