#!/usr/bin/env bash
# Phase 4: Corporate site, high availability.
# The failover tests stop a CT and always restart it (trap), as allowed by
# CLAUDE.md for HA tests.
set -euo pipefail
# shellcheck disable=SC2016 # single-quoted commands are expanded inside the CT
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

VIP=10.10.10.110
CLIENT=100   # requests are sent from test-01, inside the network
# HTTPS since task 10.1: test-01 resolves www to the VIP and trusts the internal CA.
SITE=https://www.nexicloud.sio/
declare -A CTID=([corp-web-01]=111 [corp-web-02]=112 [corp-web-03]=113 [corp-web-04]=114 [corp-lb-01]=115 [corp-lb-02]=116)

stats_pw=$(ansible-vault view --vault-password-file /root/.config/nexicloud/vault_pass \
  "$REPO_ROOT/ansible/group_vars/all/vault.yml" </dev/null 2>/dev/null | awk -F'"' '/vault_haproxy_stats_password/ {print $2}')

# shellcheck disable=SC2317 # called by the EXIT trap
restore() {
  for ct in "${CTID[@]}"; do
    pct status "$ct" | grep -q running || pct start "$ct" >/dev/null 2>&1 || true
  done
}
trap restore EXIT

# backends N: X-Backend values of N requests on the VIP, one per line.
backends() {
  pct exec "$CLIENT" -- bash -c "for i in \$(seq 1 $1); do curl -s -o /dev/null -D - --max-time 5 $SITE | awk 'tolower(\$1)==\"x-backend:\" {print \$2}' | tr -d '\r'; done"
}
# codes N INTERVAL: HTTP codes of N requests spaced by INTERVAL seconds.
codes() {
  pct exec "$CLIENT" -- bash -c "for i in \$(seq 1 $1); do curl -s -o /dev/null -w '%{http_code}\n' --max-time 5 $SITE; sleep $2; done"
}
vip_holder() {
  for lb in corp-lb-01 corp-lb-02; do
    if pct exec "${CTID[$lb]}" -- ip -4 -o addr show eth0 | grep -q " $VIP/"; then echo "$lb"; return; fi
  done
  echo none
}
wait_backend_up() {  # both LBs report $1 UP (CSV stats: col 2 = server, col 18 = status)
  for _ in $(seq 1 30); do
    local up=0 lb
    for lb in 115 116; do
      curl -s --max-time 3 -u "admin:$stats_pw" "https://10.10.10.$lb:8404/;csv" \
        | awk -F, -v s="$1" '$1 == "be_corp_web" && $2 == s && $18 == "UP" {found=1} END {exit !found}' && up=$((up + 1))
    done
    (( up == 2 )) && return 0
    sleep 1
  done
  return 1
}

section "4.1 Trois backends Nginx (et corp-web-04 du scale-out)"
for h in corp-web-01 corp-web-02 corp-web-03 corp-web-04; do
  ct=${CTID[$h]}
  hdr=$(pct exec "$CLIENT" -- curl -s -o /dev/null -D - --compressed -H 'Accept-Encoding: gzip' "http://10.10.10.$ct/" | tr -d '\r')
  if grep -qi "^x-backend: $h$" <<< "$hdr"; then pass "$h serves with X-Backend: $h"; else fail "$h X-Backend header"; fi
  if grep -qi '^content-encoding: gzip' <<< "$hdr"; then pass "$h: gzip enabled"; else fail "$h: gzip enabled"; fi
  css=$(pct exec "$CLIENT" -- curl -s -o /dev/null -D - "http://10.10.10.$ct/style.css" | tr -d '\r')
  if grep -qi '^cache-control:.*max-age=604800' <<< "$css"; then pass "$h: browser cache on static assets (7 days)"; else fail "$h: browser cache on static assets"; fi
  assert_cmd "$h: worker_connections 1024" pct exec "$ct" -- grep -q 'worker_connections 1024;' /etc/nginx/nginx.conf
done

section "4.2 Load-balancers HAProxy + Keepalived"
holder=$(vip_holder)
if [[ "$holder" == corp-lb-01 ]]; then pass "VIP $VIP held by corp-lb-01 (MASTER)"; else fail "VIP $VIP held by $holder (expected corp-lb-01)"; fi
distinct=$(backends 30 | grep -v corp-web-04 | sort | uniq -c)
if [[ $(wc -l <<< "$distinct") -eq 3 ]]; then pass "requests on the VIP reach the 3 initial backends: $(tr -s ' \n' ' ' <<< "$distinct")"; else fail "requests on the VIP: $(tr -s ' \n' ' ' <<< "$distinct")"; fi

# Stats page (through the host port forward, password from the vault).
assert_http "stats page refuses anonymous access" "https://192.168.1.222:12256/" 401
assert_http "stats page with credentials (host port 12256, HTTPS)" "https://192.168.1.222:12256/" 200 -u "admin:$stats_pw"
assert_http "Corporate site through the host port 443" "https://192.168.1.222/" 200

# Backend failure: every request must still get a 200.
pct stop 112
all=$(codes 30 0.2)
pct start 112
n200=$(grep -c '^200$' <<< "$all" || true)
if (( n200 == 30 )); then pass "corp-web-02 stopped: 30/30 HTTP 200"; else fail "corp-web-02 stopped: $n200/30 HTTP 200 ($(sort <<< "$all" | uniq -c | tr -s ' \n' ' '))"; fi
if wait_backend_up corp-web-02; then pass "corp-web-02 back UP in HAProxy after restart"; else fail "corp-web-02 back UP in HAProxy"; fi

# Load-balancer failure: the VIP must move to corp-lb-02 in less than 5 s.
pct stop 115 >/dev/null &
stop_pid=$!
start=$(date +%s.%N)
moved=""
while (( $(awk -v s="$start" -v n="$(date +%s.%N)" 'BEGIN {print (n - s < 10)}') )); do
  if pct exec 116 -- ip -4 -o addr show eth0 | grep -q " $VIP/"; then
    moved=$(awk -v s="$start" -v n="$(date +%s.%N)" 'BEGIN {printf "%.1f", n - s}'); break
  fi
  sleep 0.2
done
wait "$stop_pid"
if [[ -n "$moved" ]] && awk -v m="$moved" 'BEGIN {exit !(m < 5)}'; then pass "corp-lb-01 stopped: VIP on corp-lb-02 after ${moved}s (< 5 s)"; else fail "corp-lb-01 stopped: VIP moved after '${moved:-never}' s"; fi
all=$(codes 10 0.2)
n200=$(grep -c '^200$' <<< "$all" || true)
if (( n200 == 10 )); then pass "service answers through corp-lb-02 (10/10 HTTP 200)"; else fail "service through corp-lb-02: $n200/10"; fi
pct start 115
for _ in $(seq 1 20); do [[ $(vip_holder) == corp-lb-01 ]] && break; sleep 1; done
if [[ $(vip_holder) == corp-lb-01 ]]; then pass "corp-lb-01 restarted and holds the VIP again"; else fail "VIP holder after restart: $(vip_holder)"; fi

section "4.3 Scale-out (corp-web-04)"
distinct=$(backends 40 | sort | uniq -c)
if [[ $(wc -l <<< "$distinct") -eq 4 ]]; then pass "40 requests on the VIP reach 4 backends: $(tr -s ' \n' ' ' <<< "$distinct")"; else fail "40 requests: $(tr -s ' \n' ' ' <<< "$distinct")"; fi
assert_cmd "corp-web-04 is in the pool nexicloud (created through the API token)" \
  bash -c "pvesh get /pools/nexicloud --output-format json | jq -e '.members[] | select(.vmid == 114)'"

# Continuous load from test-01 (one request every 50 ms, HTTP code + backend
# of each request) while HAProxy is reloaded 3 times on each load-balancer:
# the reload is what registers a new backend.
pct exec "$CLIENT" -- bash -c 'rm -f /root/load.log /root/stop-load
  nohup bash -c "while [ ! -f /root/stop-load ]; do curl -s -o /dev/null --max-time 5 -w \"%{http_code} %header{x-backend}\n\" '"$SITE"' >> /root/load.log; sleep 0.05; done" >/dev/null 2>&1 &'
sleep 2
for _ in 1 2 3; do
  for lb in 115 116; do pct exec "$lb" -- systemctl reload haproxy; sleep 1; done
done
# The playbook itself, re-run under load: idempotent, nothing to change.
recap=$("$REPO_ROOT/infra/proxmox/ansible.sh" ansible-playbook playbooks/scale_corporate.yml 2>&1 | grep -E ': ok=[0-9]+' || true)
sleep 2
pct exec "$CLIENT" -- bash -c 'touch /root/stop-load; sleep 1'
load=$(pct exec "$CLIENT" -- cat /root/load.log)
total=$(grep -c . <<< "$load" || true)
errors=$(grep -vc '^200 ' <<< "$load" || true)
if (( total >= 100 && errors == 0 )); then
  pass "6 HAProxy reloads + playbook re-run under load: $total/$total HTTP 200"
else
  fail "under load: $errors errors out of $total requests ($(awk '{print $1}' <<< "$load" | sort | uniq -c | tr -s ' \n' ' '))"
fi
if [[ -n "$recap" ]] && ! grep -qvE 'changed=0 +unreachable=0 +failed=0' <<< "$recap"; then
  pass "scale_corporate.yml is idempotent (changed=0)"
else
  fail "scale_corporate.yml re-run: $(tr -s ' ' <<< "$recap" | tr '\n' ';')"
fi

summary
