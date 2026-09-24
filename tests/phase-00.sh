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

section "0.4 Repo GitHub et arborescence"
for d in infra/proxmox ansible/inventory ansible/group_vars ansible/roles ansible/playbooks \
         docker tests backups docs/test-reports docs/runbooks .github/workflows; do
  assert_cmd "directory $d exists" test -d "$REPO_ROOT/$d"
done
for pattern in .env '*.pem' '*.key' .vault_pass 'backups/*'; do
  assert_cmd ".gitignore contains $pattern" grep -qxF -- "$pattern" "$REPO_ROOT/.gitignore"
done
for fn in pass fail assert_http assert_cmd; do
  assert_cmd "tests/lib.sh defines $fn" declare -F "$fn"
done
assert_cmd "tests/run_all.sh is executable" test -x "$REPO_ROOT/tests/run_all.sh"
assert_cmd "pre-commit run --all-files passes" \
  bash -c "cd '$REPO_ROOT' && pre-commit run --all-files"
assert_cmd "gh repo view responds" \
  gh repo view BiologyDropOut/NexiCloudB1 --json visibility
assert_cmd "GitHub repo is private" \
  bash -c "gh repo view BiologyDropOut/NexiCloudB1 --json visibility -q .visibility | grep -qx PRIVATE"
remote_head=$(git -C "$REPO_ROOT" ls-remote origin refs/heads/main | cut -f1)
if [[ -n "$remote_head" ]] && git -C "$REPO_ROOT" merge-base --is-ancestor "$remote_head" HEAD; then
  pass "push visible on GitHub (origin/main = ${remote_head:0:7})"
else
  fail "push visible on GitHub"
fi

section "0.5 CI de lint sur GitHub"
assert_file_nonempty ".github/workflows/lint.yml exists" "$REPO_ROOT/.github/workflows/lint.yml"
head_sha=$(git -C "$REPO_ROOT" rev-parse origin/main)
lint_run=$(gh run list -R BiologyDropOut/NexiCloudB1 --workflow lint.yml --commit "$head_sha" -L 1 \
  --json status,conclusion -q '.[0] | "\(.status)/\(.conclusion)"' 2>/dev/null || true)
if [[ "$lint_run" == "completed/success" ]]; then
  pass "lint workflow green on origin/main (${head_sha:0:7})"
else
  fail "lint workflow green on origin/main (${head_sha:0:7}): ${lint_run:-no run}"
fi

summary
