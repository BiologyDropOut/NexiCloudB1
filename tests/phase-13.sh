#!/usr/bin/env bash
# Phase 13: Passbolt password manager.
set -euo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

PB=103 CLIENT=100 VIP=10.10.10.110
URL=https://passbolt.nexicloud.sio
# Human administrator: read from the Ansible variables (single source of truth).
ADMIN=$(sed -n 's/^passbolt_admin: {email: \([^,]*\),.*/\1/p' "$REPO_ROOT/ansible/group_vars/all/passbolt.yml")
pb() { pct exec "$PB" -- /opt/passbolt/passbolt.sh "$@"; }

section "13.1 Serveur Passbolt"
assert_cmd "CT $PB (passbolt-01) running" bash -c "pct status $PB | grep -q running"
states=$(pb compose ps --format '{{.Service}}={{.Health}}' 2>/dev/null | sort | tr '\n' ' ')
if [[ "$states" == "db=healthy passbolt=healthy " ]]; then pass "stack healthy: $states"; else fail "stack: '$states'"; fi
health=$(pb cake passbolt healthcheck 2>&1 || true)
if grep -q '\[PASS\]' <<< "$health" && ! grep -q '\[FAIL\]' <<< "$health"; then
  pass "Passbolt healthcheck: $(grep -c '\[PASS\]' <<< "$health") PASS, no FAIL ($(grep -c '\[WARN\]' <<< "$health") WARN)"
else
  fail "Passbolt healthcheck: $(grep -E '\[FAIL\]' <<< "$health" | head -3 | tr -s ' \n' ' ')"
fi
assert_cmd "image pinned by digest" pct exec "$PB" -- grep -q 'image: passbolt/passbolt:.*@sha256:' /opt/passbolt/compose.yaml

# Through HAProxy, with a certificate of the internal CA (test-01 trusts it).
status=$(pct exec "$CLIENT" -- curl -s --max-time 10 "$URL/healthcheck/status.json" || true)
if jq -e '.header.status == "success"' <<< "$status" >/dev/null 2>&1; then pass "$URL/healthcheck/status.json: success (from test-01, TLS verified)"; else fail "status.json from test-01: ${status:0:120}"; fi
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 --resolve "passbolt.nexicloud.sio:443:192.168.1.222" "$URL/auth/login")
if [[ "$code" == 200 ]]; then pass "login page through the host port 443 (home LAN path): 200"; else fail "login page through the host: $code"; fi
ts_ip=$(ip -4 -br addr show tailscale0 2>/dev/null | awk '{print $3}' | cut -d/ -f1 || true)
if [[ -n "$ts_ip" ]]; then
  code=$(curl -s -o /dev/null -w '%{http_code}' --interface "$ts_ip" --resolve "passbolt.nexicloud.sio:443:$VIP" "$URL/auth/login")
  if [[ "$code" == 403 ]]; then pass "refused from other networks (Tailscale: 403)"; else fail "from Tailscale: $code"; fi
fi
http=$(pct exec "$CLIENT" -- curl -s -o /dev/null -w '%{http_code} %{redirect_url}' --max-time 10 http://passbolt.nexicloud.sio/)
if [[ "$http" == "301 $URL/" ]]; then pass "HTTP -> 301 HTTPS"; else fail "HTTP: $http"; fi
if pct exec "$CLIENT" -- curl -sI --max-time 10 "$URL/auth/login" | tr -d '\r' | grep -qi '^strict-transport-security:'; then
  pass "HSTS header"
else
  fail "no HSTS header"
fi

# Direct access to the container port: only the load-balancers (forward hook).
if pct exec "$CLIENT" -- timeout 3 bash -c "</dev/tcp/10.10.10.$PB/8080" 2>/dev/null; then fail "port 8080 reachable from test-01"; else pass "port 8080 filtered for test-01"; fi
assert_cmd "port 8080 reachable from corp-lb-01" pct exec 115 -- timeout 3 bash -c "</dev/tcp/10.10.10.$PB/8080"
assert_cmd "passbolt-01 in the vzdump job of the critical CTs" bash -c \
  "pvesh get /cluster/backup/nexicloud-critical --output-format json | jq -e '.vmid | split(\",\") | index(\"$PB\")'"
assert_cmd "daily backup timer active" pct exec "$PB" -- systemctl is-active --quiet passbolt-backup.timer
probe=$(curl -s --max-time 10 --data-urlencode "query=probe_success{instance=\"$URL/healthcheck/status.json\"}" \
  http://10.10.10.141:9090/api/v1/query | jq -r '.data.result[0].value[1] // "none"')
if [[ "$probe" == 1 ]]; then pass "blackbox probe of Passbolt UP in Prometheus"; else fail "blackbox probe: $probe"; fi

section "13.2 Comptes"
accounts=$(pb sql "SELECT u.username, u.active, r.name FROM users u JOIN roles r ON r.id = u.role_id WHERE u.deleted = 0" 2>/dev/null || true)
for want in "ansible@nexicloud.sio	1	user" "$ADMIN	1	admin"; do
  if grep -qxF "$want" <<< "$accounts"; then pass "account active with its role: ${want//	/ }"; else fail "account not active: ${want%%	*} ($(grep -F "${want%%	*}" <<< "$accounts" | tr '\t' ' '))"; fi
done
assert_cmd "technical account key on ansible-01 only (0600, not on passbolt-01)" bash -c \
  "[[ \$(pct exec 102 -- stat -c %a /home/nexiadmin/.passbolt/ansible.key.asc) == 600 ]] && ! pct exec $PB -- test -e /home/nexiadmin/.passbolt"
login=$("$REPO_ROOT/infra/proxmox/ansible.sh" ansible-playbook playbooks/passbolt_accounts.yml 2>&1 || true)
if grep -qE '"ansible@nexicloud.sio +\| user *"' <<< "$login"; then pass "go-passbolt-cli logs in as ansible@nexicloud.sio"; else fail "go-passbolt-cli login"; fi
if grep -qE '^localhost +: ok=[0-9]+ +changed=0 .*failed=0' <<< "$login" && grep -qE '^passbolt-01 +: ok=[0-9]+ +changed=0 .*failed=0' <<< "$login"; then
  pass "passbolt_accounts.yml idempotent (changed=0)"
else
  fail "passbolt_accounts.yml: $(grep -E ': ok=' <<< "$login" | tr -s ' ' | tr '\n' ';')"
fi

section "13.3 Import de tous les mots de passe"
sync=$("$REPO_ROOT/infra/proxmox/ansible.sh" ansible-playbook playbooks/passbolt_sync.yml 2>&1 || true)
if grep -qE '^localhost +: ok=[0-9]+ +changed=0 .*failed=0' <<< "$sync"; then pass "passbolt_sync.yml idempotent (changed=0)"; else fail "passbolt_sync.yml: $(grep -E ': ok=' <<< "$sync" | tr -s ' ')"; fi
nvault=$(ansible-vault view --vault-password-file /root/.config/nexicloud/vault_pass "$REPO_ROOT/ansible/group_vars/all/vault.yml" | grep -c '^vault_')
want=$((nvault + 1))   # every vault variable + the vault password
folder=$(pb sql "SELECT id FROM folders WHERE name = 'NexiCloud PoC'" 2>/dev/null | head -n 1)
# folders_relations holds one row per user and item: count distinct resources.
names=$(pb sql "SELECT DISTINCT r.id, r.name FROM resources r JOIN folders_relations f ON f.foreign_id = r.id AND f.foreign_model = 'Resource'
  WHERE f.folder_parent_id = '$folder' AND r.deleted = 0" 2>/dev/null | cut -f2 | sort)
n=$(grep -c . <<< "$names" || true) dup=$(uniq -d <<< "$names" | grep -c . || true)
if [[ -n "$folder" && "$n" -eq "$want" && "$dup" -eq 0 ]]; then pass "folder « NexiCloud PoC »: $n secrets ($nvault vault variables + vault password), no duplicate"; else fail "folder: $n secrets (expected $want), $dup duplicate(s)"; fi
# A decrypted secret equals the vault value (compared through hashes, never printed).
v=$(ansible-vault view --vault-password-file /root/.config/nexicloud/vault_pass "$REPO_ROOT/ansible/group_vars/all/vault.yml" | awk '/^vault_grafana_admin_password:/ {print $2}' | tr -d '"' | sha256sum)
bot=$(ansible-vault view --vault-password-file /root/.config/nexicloud/vault_pass "$REPO_ROOT/ansible/group_vars/all/vault.yml" | awk '/^vault_passbolt_bot_passphrase:/ {print $2}')
# shellcheck disable=SC2016 # $PW is expanded inside the CT
got=$(pct exec 102 -- env PW="$bot" sh -c '/usr/local/bin/passbolt --serverAddress https://passbolt.nexicloud.sio --userPrivateKeyFile /home/nexiadmin/.passbolt/ansible.key.asc --mfaMode none --userPassword="$PW" list resource -j --column name --column password' \
  | jq -r '.[] | select(.name == "Grafana (admin)") | .password' | sha256sum)
if [[ "$v" == "$got" ]]; then pass "decrypted « Grafana (admin) » = vault_grafana_admin_password"; else fail "decrypted secret differs from the vault"; fi
admin=$(pb sql "SELECT id FROM users WHERE username = '$ADMIN' AND active = 1 AND deleted = 0" 2>/dev/null || true)
shared=$(pb sql "SELECT COUNT(*) FROM permissions WHERE aro_foreign_key = '${admin:-none}' AND type = 15 AND aco = 'Resource'" 2>/dev/null || echo 0)
if [[ -n "$admin" && "$shared" -ge "$want" ]]; then pass "all $want secrets shared with the administrator (owner)"; else fail "shared with the administrator: ${shared:-0}/$want (registration done: ${admin:+yes}${admin:-no})"; fi

section "Compte développeur cypadmin (2026-12-11)"
DEV=cypadmin@nexicloud.sio
dev=$(pb sql "SELECT u.id, u.active, r.name FROM users u JOIN roles r ON r.id = u.role_id WHERE u.username = '$DEV' AND u.deleted = 0" 2>/dev/null || true)
IFS=$'\t' read -r dev_id dev_active dev_role <<< "$dev"
if [[ -n "$dev_id" && "$dev_role" == user ]]; then pass "Passbolt account $DEV registered, role user"; else fail "Passbolt account $DEV: '${dev//	/ }'"; fi
if [[ "$dev_active" == 1 ]]; then
  dshared=$(pb sql "SELECT COUNT(*) FROM permissions WHERE aro_foreign_key = '$dev_id' AND type >= 1 AND aco = 'Resource'" 2>/dev/null || echo 0)
  if [[ "$dshared" -ge "$want" ]]; then pass "all $want secrets shared with $DEV"; else fail "shared with $DEV: ${dshared:-0}/$want (run passbolt_sync.yml)"; fi
else
  log "[INFO] $DEV has not completed the registration: secrets shared by passbolt_sync.yml afterwards"
fi
role=$(pct exec 123 -- /usr/local/bin/wp user get cypadmin --field=roles --path=/var/www/boutique --allow-root 2>/dev/null || true)
if [[ "$role" == administrator ]]; then pass "WordPress boutique: cypadmin administrator"; else fail "WordPress boutique: cypadmin role '$role'"; fi
role=$(pct exec 133 -- sh -c 'cd /opt/boutique && ./compose.sh exec -T php wp --allow-root user get cypadmin --field=roles' 2>/dev/null | tr -d '\r' || true)
if [[ "$role" == administrator ]]; then pass "WordPress staging: cypadmin administrator"; else fail "WordPress staging: cypadmin role '$role'"; fi

summary
