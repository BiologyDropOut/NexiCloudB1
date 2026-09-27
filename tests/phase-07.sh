#!/usr/bin/env bash
# Phase 7: staging and CI/CD.
# The end-to-end test commits a new banner text on develop (shop-theme-plugins)
# and waits for it on the staging: this is the acceptance criterion of 7.2.
set -euo pipefail
# shellcheck disable=SC2016 # single-quoted commands are expanded inside the CT
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

STAGING=133 CI=132 CLIENT=100
VIP=10.10.10.110
REPO_API="https://git.nexicloud.sio/api/v1/repos/nexicloud/shop-theme-plugins"
# HTTPS through HAProxy on the VIP (the host trusts the internal CA, task 10.1).
TO_VIP=(--resolve "git.nexicloud.sio:443:$VIP" --resolve "staging.nexicloud.sio:443:$VIP" --resolve "boutique.nexicloud.sio:443:$VIP")
PLUGIN=plugins/nexicloud-demo/nexicloud-demo.php
admin_pw=$(cd "$REPO_ROOT/ansible" && ansible-vault view group_vars/all/vault.yml </dev/null 2>/dev/null | awk -F'"' '/vault_gitea_admin_password/ {print $2}')
gapi() { curl -s --max-time 20 -u "giteaadmin:$admin_pw" "${TO_VIP[@]}" -H 'Content-Type: application/json' "$@"; }
staging_page() { curl -s --max-time 10 "${TO_VIP[@]}" "$@" https://staging.nexicloud.sio/; }

section "7.1 Hôte Docker de staging"
assert_cmd "CT $STAGING (staging-01) has nesting=1,keyctl=1" bash -c "pct config $STAGING | grep -qx 'features: nesting=1,keyctl=1'"
assert_cmd "Docker active on staging-01" pct exec "$STAGING" -- systemctl is-active --quiet docker
states=$(pct exec "$STAGING" -- /opt/boutique/compose.sh ps --format '{{.Service}}={{.Health}}{{.State}}' | sort | tr '\n' ' ')
if [[ "$states" == "db=healthyrunning nginx=running php=healthyrunning " ]]; then pass "compose stack up: $states"; else fail "compose stack: $states"; fi
assert_cmd "base Dockerfile passes hadolint" bash -c "cd '$REPO_ROOT' && hadolint docker/boutique/php/Dockerfile"
code=$(pct exec "$CLIENT" -- curl -s -o /dev/null -w '%{http_code}' --max-time 10 https://staging.nexicloud.sio/)
if [[ "$code" == 200 ]]; then pass "staging.nexicloud.sio answers 200 (from test-01, internal DNS)"; else fail "staging from test-01: $code"; fi
code=$(staging_page -o /dev/null -w '%{http_code}' --interface 192.168.1.222)
if [[ "$code" == 200 ]]; then pass "staging allowed from the home LAN (192.168.1.x)"; else fail "staging from the home LAN: $code"; fi
ts_ip=$(ip -4 -br addr show tailscale0 2>/dev/null | awk '{print $3}' | cut -d/ -f1 || true)
if [[ -n "$ts_ip" ]]; then
  code=$(staging_page -o /dev/null -w '%{http_code}' --interface "$ts_ip")
  if [[ "$code" == 403 ]]; then pass "staging refused from other networks (Tailscale: 403)"; else fail "staging from Tailscale: $code"; fi
fi
assert_cmd "32473 not exposed (staging goes through port 80)" bash -c "! nft list chain ip portfw portfw | grep -q 'dport 32473 '"

section "7.2 Runner CI et pipeline"
assert_cmd "gitea-runner active on ci-01" pct exec "$CI" -- systemctl is-active --quiet gitea-runner
# The CI keys only reach gateway scripts.
denied=$(pct exec "$CI" -- su - runner -c 'ssh staging id 2>&1; ssh prod-deploy id 2>&1; ssh staging "deploy abc1234; id" 2>&1' || true)
if [[ $(grep -cE '^(denied|invalid reference)' <<< "$denied") -eq 3 ]]; then
  pass "CI keys restricted to the gateways (arbitrary commands refused)"
else
  fail "CI gateways accepted a command: $denied"
fi

# End-to-end: commit on develop -> pipeline -> visible on the staging < 5 min.
marker="Test CI $(date +%Y%m%d-%H%M%S)"
current=$(gapi "$REPO_API/contents/$PLUGIN?ref=develop")
sha=$(jq -r .sha <<< "$current")
new_content=$(jq -r .content <<< "$current" | base64 -d | sed -E "s/^const NEXICLOUD_DEMO_BANNER = .*/const NEXICLOUD_DEMO_BANNER = '$marker';/" | base64 -w0)
start=$(date +%s)
commit=$(gapi -X PUT "$REPO_API/contents/$PLUGIN" \
  -d "{\"branch\":\"develop\",\"sha\":\"$sha\",\"message\":\"test: bannière « $marker »\",\"content\":\"$new_content\"}" | jq -r .commit.sha)
if [[ "$commit" =~ ^[0-9a-f]{40}$ ]]; then pass "commit ${commit:0:8} pushed on develop"; else fail "commit on develop failed"; fi

seen=""
while (( $(date +%s) - start < 300 )); do
  # Captured first: "curl | grep -q" can fail on SIGPIPE under pipefail.
  page=$(staging_page || true)
  if grep -qF "$marker" <<< "$page"; then seen=$(( $(date +%s) - start )); break; fi
  sleep 5
done
if [[ -n "$seen" ]]; then pass "change visible on the staging after ${seen}s (< 5 min)"; else fail "change not visible on the staging after 5 min"; fi

run=""
for _ in $(seq 1 60); do
  run=$(gapi "$REPO_API/actions/runs?limit=20" | jq -c --arg c "$commit" '[.workflow_runs[] | select(.head_sha == $c)][0]')
  [[ $(jq -r '.status // ""' <<< "$run") == completed ]] && break
  sleep 5
done
conclusion=$(jq -r '.conclusion // "none"' <<< "$run")
jobs=$(gapi "$REPO_API/actions/runs/$(jq -r .id <<< "$run")/jobs" | jq -r '[.jobs[] | "\(.name)=\(.conclusion)"] | join(" ")')
if [[ "$conclusion" == success ]]; then pass "pipeline green: $jobs"; else fail "pipeline $conclusion: $jobs"; fi
for job in lint build deploy-staging smoke-test; do
  if grep -qw "$job=success" <<< "$jobs"; then pass "job $job succeeded"; else fail "job $job: $jobs"; fi
done
if grep -qw "deploy-prod=skipped" <<< "$jobs"; then pass "deploy-prod not run on a develop push (manual, main only)"; else fail "deploy-prod on develop: $jobs"; fi
# Production is untouched by a develop commit.
prod_page=$(curl -s --max-time 10 "${TO_VIP[@]}" https://boutique.nexicloud.sio/ || true)
if grep -qF "$marker" <<< "$prod_page"; then
  fail "develop change leaked to production"
else
  pass "production unchanged by the develop commit"
fi

summary
