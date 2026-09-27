#!/usr/bin/env bash
# Phase 6: internal Git server (Gitea).
# The SSH test uses a dedicated account and repository (smoketest/probe),
# created once through the admin API; each run pushes one commit there.
set -euo pipefail
# shellcheck disable=SC2016 # single-quoted commands are expanded inside the CT
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

GIT_CT=131 CLIENT=100
VIP=10.10.10.110
GIT_HOST=git.nexicloud.sio
SSH_PORT=31913
admin_pw=$(cd "$REPO_ROOT/ansible" && ansible-vault view group_vars/all/vault.yml </dev/null 2>/dev/null | awk -F'"' '/vault_gitea_admin_password/ {print $2}')

# HTTPS through HAProxy on the VIP (the host trusts the internal CA, task 10.1).
GIT_URL="https://$GIT_HOST"
TO_VIP=(--resolve "$GIT_HOST:443:$VIP")
# gapi METHOD PATH [JSON]: Gitea API as admin.
gapi() {
  local args=(-s --max-time 15 -u "giteaadmin:$admin_pw" "${TO_VIP[@]}" -X "$1")
  [[ -n "${3:-}" ]] && args+=(-H 'Content-Type: application/json' -d "$3")
  curl "${args[@]}" "$GIT_URL/api/v1$2"
}
gcode() { curl -s -o /dev/null -w '%{http_code}' --max-time 15 "$@"; }

section "6.1 Serveur Git (Gitea)"
assert_cmd "CT $GIT_CT (git-01) is running" bash -c "pct status $GIT_CT | grep -q running"
assert_cmd "gitea service active" pct exec "$GIT_CT" -- systemctl is-active --quiet gitea
code=$(pct exec "$CLIENT" -- curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$GIT_URL/user/login")
if [[ "$code" == 200 ]]; then pass "web UI answers 200 on $GIT_URL (from test-01, internal DNS)"; else fail "web UI from test-01: $code"; fi
code=$(gcode --resolve "$GIT_HOST:443:192.168.1.222" "$GIT_URL/user/login")
if [[ "$code" == 200 ]]; then pass "web UI answers 200 through the host port 443"; else fail "web UI through the host: $code"; fi
anon=$(curl -s --max-time 15 -w '\n%{http_code}' "${TO_VIP[@]}" "$GIT_URL/api/v1/repos/nexicloud/shop-theme-plugins")
code=$(tail -n1 <<< "$anon")
if [[ "$code" =~ ^40[134]$ ]] && ! grep -q '"full_name"' <<< "$anon"; then pass "private code hidden from anonymous users (HTTP $code)"; else fail "anonymous access to the private repo: HTTP $code"; fi
# Gitea answers 200 on /user/sign_up but only shows a message, without the form fields.
signup=$(curl -s --max-time 15 "${TO_VIP[@]}" "$GIT_URL/user/sign_up")
if grep -q 'Registration is disabled' <<< "$signup" && ! grep -q 'name="user_name"' <<< "$signup"; then
  pass "self-registration disabled (no sign-up form)"
else
  fail "self-registration form available"
fi
assert_cmd "12123 not exposed (web goes through ports 80/443)" bash -c "! nft list chain ip portfw portfw | grep -q 'dport 12123 '"

# Same SSH host key directly, through the VIP and through the host.
keys=$(for t in "10.10.10.$GIT_CT 2222" "$VIP $SSH_PORT" "192.168.1.222 $SSH_PORT"; do
  read -r host port <<< "$t"
  ssh-keyscan -T 5 -t ed25519 -p "$port" "$host" 2>/dev/null | awk '!/^#/ {print $3}'; done | sort -u)
if [[ $(grep -c . <<< "$keys") -eq 1 ]]; then pass "Git SSH reachable on git-01:2222, VIP:$SSH_PORT and host:$SSH_PORT (same host key)"; else fail "Git SSH host keys differ or unreachable: $keys"; fi

# Clone + push over SSH from another CT (test-01).
pct exec "$CLIENT" -- bash -c '[ -f /root/.ssh/id_ed25519_gitea ] || ssh-keygen -q -t ed25519 -N "" -C test-01-smoketest -f /root/.ssh/id_ed25519_gitea'
client_key=$(pct exec "$CLIENT" -- cat /root/.ssh/id_ed25519_gitea.pub)
if [[ $(gcode -u "giteaadmin:$admin_pw" "${TO_VIP[@]}" "$GIT_URL/api/v1/users/smoketest") != 200 ]]; then
  gapi POST /admin/users "{\"username\":\"smoketest\",\"email\":\"smoketest@nexicloud.sio\",\"password\":\"$(openssl rand -hex 16)\",\"must_change_password\":false}" >/dev/null
fi
if ! gapi GET /users/smoketest/keys | grep -qF "${client_key%% test-01*}"; then
  gapi POST /admin/users/smoketest/keys "{\"title\":\"test-01\",\"key\":\"$client_key\"}" >/dev/null
fi
if [[ $(gcode -u "giteaadmin:$admin_pw" "${TO_VIP[@]}" "$GIT_URL/api/v1/repos/smoketest/probe") != 200 ]]; then
  gapi POST /admin/users/smoketest/repos '{"name":"probe","private":true,"auto_init":true,"default_branch":"main"}' >/dev/null
fi
marker="smoke-$(date +%s%N)"
push_out=$(pct exec "$CLIENT" -- bash -c "set -e
  export GIT_SSH_COMMAND='ssh -i /root/.ssh/id_ed25519_gitea -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/root/.ssh/known_hosts_gitea'
  rm -rf /root/probe && git clone -q ssh://git@$GIT_HOST:$SSH_PORT/smoketest/probe.git /root/probe
  cd /root/probe && echo $marker > smoke.txt && git add smoke.txt
  git -c user.name=test-01 -c user.email=test-01@nexicloud.sio commit -q -m $marker
  git push -q origin main && cd / && rm -rf /root/probe && echo PUSHED" 2>&1 || true)
last=$(gapi GET "/repos/smoketest/probe/commits?sha=main&limit=1" | jq -r '.[0].commit.message' 2>/dev/null | tr -d '\n')
if [[ "$push_out" == *PUSHED* && "$last" == "$marker" ]]; then
  pass "SSH clone + push from test-01 (commit $marker on main)"
else
  fail "SSH clone + push from test-01: $(tail -n 3 <<< "$push_out" | tr '\n' ' ') / last commit '$last'"
fi

section "6.2 Code de la boutique versionné"
repo=$(gapi GET /repos/nexicloud/shop-theme-plugins)
if [[ $(jq -r '.private' <<< "$repo" 2>/dev/null) == true ]]; then pass "repo nexicloud/shop-theme-plugins exists and is private"; else fail "repo nexicloud/shop-theme-plugins"; fi
branches=$(gapi GET /repos/nexicloud/shop-theme-plugins/branches | jq -r '.[].name' 2>/dev/null | sort | tr '\n' ' ')
if [[ "$branches" == "develop main " ]]; then pass "branches main (prod) and develop (staging)"; else fail "branches: $branches"; fi
plugin=$(gapi GET "/repos/nexicloud/shop-theme-plugins/raw/plugins/nexicloud-demo/nexicloud-demo.php?ref=main")
if grep -q 'Plugin Name: NexiCloud Demo' <<< "$plugin"; then pass "demo plugin present on main"; else fail "demo plugin missing on main"; fi

summary
