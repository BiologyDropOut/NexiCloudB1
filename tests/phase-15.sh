#!/usr/bin/env bash
# Phase 15: infrastructure map, served by HAProxy behind a password, whose
# credentials are in the vault and in Passbolt. Read-only (replayable).
set -euo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

CLIENT=100 VIP=10.10.10.110 PB=103
HOST=infra.nexicloud.sio URL=https://infra.nexicloud.sio USER_NAME=RootPaul2
VAULT="$REPO_ROOT/ansible/group_vars/all/vault.yml"
VAULT_PASS=/root/.config/nexicloud/vault_pass
PAGE="$REPO_ROOT/ansible/roles/haproxy/files/infra"

vault=$(ansible-vault view --vault-password-file "$VAULT_PASS" "$VAULT")
# Real YAML parsing: the password may contain quotes and special characters.
pw=$(python3 -I -c 'import sys, yaml; print(yaml.safe_load(sys.stdin)["vault_infra_map_password"])' <<< "$vault")
bot=$(awk '/^vault_passbolt_bot_passphrase:/ {print $2}' <<< "$vault")
# Human administrator: read from the Ansible variables (single source of truth).
ADMIN=$(sed -n 's/^passbolt_admin: {email: \([^,]*\),.*/\1/p' "$REPO_ROOT/ansible/group_vars/all/passbolt.yml")
code() { pct exec "$CLIENT" -- curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$@"; }
# authed <curl args...>: same, with the account (password passed through the environment).
# shellcheck disable=SC2016 # $PW is expanded inside the CT
authed() { pct exec "$CLIENT" -- env PW="$pw" sh -c 'curl -s --max-time 10 -u "'"$USER_NAME"':$PW" "$@"' sh "$@"; }

section "15.1 Page du schéma de l'infrastructure"
if [[ -n "$pw" ]]; then pass "password in the vault (vault_infra_map_password)"; else fail "vault_infra_map_password missing"; fi
c=$(code "$URL/")
if [[ "$c" == 401 ]]; then pass "page without password: 401 (from test-01, TLS verified)"; else fail "page without password: $c"; fi
c=$(code -u "$USER_NAME:wrong-$RANDOM" "$URL/")
if [[ "$c" == 401 ]]; then pass "wrong password: 401"; else fail "wrong password: $c"; fi
for f in / /app.js; do
  c=$(authed -o /dev/null -w '%{http_code}' "$URL$f")
  if [[ "$c" == 200 ]]; then pass "$URL$f with the password: 200"; else fail "$URL$f with the password: $c"; fi
done
body=$(authed "$URL/")
if grep -q '<script src="app.js">' <<< "$body"; then pass "page served is the infrastructure map"; else fail "unexpected page body"; fi
c=$(authed -o /dev/null -w '%{http_code}' "$URL/nothing")
if [[ "$c" == 404 ]]; then pass "any other path: 404"; else fail "other path: $c"; fi
c=$(pct exec "$CLIENT" -- curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://$HOST/")
if [[ "$c" == 301 ]]; then pass "HTTP redirected to HTTPS (301)"; else fail "HTTP: $c"; fi
hdr=$(authed -I "$URL/")
if grep -qi '^strict-transport-security:' <<< "$hdr" && grep -qi '^cache-control: no-store' <<< "$hdr"; then pass "HSTS and Cache-Control: no-store"; else fail "security headers missing"; fi
c=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 --resolve "$HOST:443:192.168.1.222" -K - "$URL/" <<< "user = \"$USER_NAME:${pw//\"/\\\"}\"")
if [[ "$c" == 200 ]]; then pass "through the host port 443 (home LAN path): 200"; else fail "through the host: $c"; fi
ts_ip=$(ip -4 -br addr show tailscale0 2>/dev/null | awk '{print $3}' | cut -d/ -f1 || true)
if [[ -n "$ts_ip" ]]; then
  c=$(curl -s -o /dev/null -w '%{http_code}' --interface "$ts_ip" --resolve "$HOST:443:$VIP" -K - "$URL/" <<< "user = \"$USER_NAME:${pw//\"/\\\"}\"")
  if [[ "$c" == 403 ]]; then pass "refused from other networks (Tailscale: 403, even with the password)"; else fail "from Tailscale: $c"; fi
fi
for lb in 115 116; do
  cfg=$(pct exec "$lb" -- cat /etc/haproxy/haproxy.cfg)
  if grep -qE "^ +user $USER_NAME password \\\$6\\\$" <<< "$cfg" && ! grep -qF -- "$pw" <<< "$cfg"; then
    pass "CT $lb: no clear password in haproxy.cfg (SHA-512 hash)"
  else
    fail "CT $lb: hash missing or clear password in haproxy.cfg"
  fi
done
a=$(dig +short "$HOST" @10.10.10.101) h=$(dig +short "$HOST" @192.168.1.222)
if [[ "$a" == "$VIP" && "$h" == 192.168.1.222 ]]; then pass "DNS: $HOST = $VIP (internal), 192.168.1.222 (home view)"; else fail "DNS: internal '$a', home '$h'"; fi
assert_cmd "TLS certificate covers $HOST" bash -c \
  "echo | openssl s_client -connect $VIP:443 -servername $HOST 2>/dev/null | openssl x509 -noout -ext subjectAltName | grep -q 'DNS:$HOST'"
# The map must list every CT of the plan (drift guard against cts.list).
missing=""
while read -r id name _; do
  [[ "$id" =~ ^[0-9]+$ ]] || continue
  grep -qE "^\s*\[$id, \"$name\"," "$PAGE/app.js" || missing+=" $id/$name"
done < "$REPO_ROOT/infra/proxmox/cts.list"
grep -qE '^\s*\[102, "ansible-01",' "$PAGE/app.js" || missing+=" 102/ansible-01"
if [[ -z "$missing" ]]; then pass "every CT of cts.list is on the map"; else fail "CTs missing from the map:$missing"; fi
for f in index.html app.js; do
  s=$(stat -c %s "$PAGE/$f")
  if (( s < 15000 )); then pass "$f fits in one HAProxy buffer ($s bytes < 15000)"; else fail "$f too big for http-request return: $s bytes"; fi
done

section "15.2 Identifiants dans Passbolt"
# shellcheck disable=SC2016 # $PW is expanded inside the CT
got=$(pct exec 102 -- env PW="$bot" sh -c '/usr/local/bin/passbolt --serverAddress https://passbolt.nexicloud.sio --userPrivateKeyFile /home/nexiadmin/.passbolt/ansible.key.asc --mfaMode none --userPassword="$PW" list resource -j --column name --column username --column uri --column password' \
  | jq -c '[.[] | select(.name | startswith("Schéma de l"))]')
n=$(jq length <<< "$got")
if [[ "$n" == 1 ]]; then pass "one Passbolt secret « Schéma de l'infrastructure Proxmox »"; else fail "Passbolt secret found $n time(s)"; fi
if [[ "$(jq -r '.[0].username' <<< "$got")" == "$USER_NAME" && "$(jq -r '.[0].uri' <<< "$got")" == "$URL" ]]; then pass "username $USER_NAME and URL $URL"; else fail "username/URL: $(jq -c '.[0] | {username, uri}' <<< "$got")"; fi
if [[ "$(jq -r '.[0].password' <<< "$got" | sha256sum)" == "$(printf '%s\n' "$pw" | sha256sum)" ]]; then pass "decrypted password = vault_infra_map_password"; else fail "Passbolt password differs from the vault"; fi
admin=$(pct exec "$PB" -- /opt/passbolt/passbolt.sh sql "SELECT id FROM users WHERE username = '$ADMIN' AND active = 1 AND deleted = 0" 2>/dev/null || true)
# shellcheck disable=SC2016 # $PW is expanded inside the CT
rid=$(jq -r '.[0].id // empty' <<< "$(pct exec 102 -- env PW="$bot" sh -c '/usr/local/bin/passbolt --serverAddress https://passbolt.nexicloud.sio --userPrivateKeyFile /home/nexiadmin/.passbolt/ansible.key.asc --mfaMode none --userPassword="$PW" list resource -j --column id --column name' \
  | jq -c '[.[] | select(.name == "Schéma de l'"'"'infrastructure Proxmox")]')")
own=$(pct exec "$PB" -- /opt/passbolt/passbolt.sh sql "SELECT COUNT(*) FROM permissions WHERE aro_foreign_key = '${admin:-none}' AND aco_foreign_key = '${rid:-none}' AND type = 15" 2>/dev/null || echo 0)
if [[ "$own" == 1 ]]; then pass "shared with the administrator (owner)"; else fail "not shared with the administrator ($own)"; fi
assert_file_nonempty "runbook docs/runbooks/schema-infra.md" "$REPO_ROOT/docs/runbooks/schema-infra.md"

summary
