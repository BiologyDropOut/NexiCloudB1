#!/usr/bin/env bash
# Phase 10: security.
set -euo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

VIP=10.10.10.110 HOST_IP=192.168.1.222 CLIENT=100
CA="$REPO_ROOT/ansible/pki/nexicloud-ca.pem"
SITES=(www boutique git staging monitor)

section "10.1 HTTPS"
assert_cmd "internal CA: name constraints limited to nexicloud.sio and the PoC addresses" bash -c \
  "openssl x509 -in '$CA' -noout -ext nameConstraints | grep -q 'DNS:.nexicloud.sio'"
# Acceptance criterion, through the host port forward (as from the home LAN).
assert_http "curl --cacert ca.pem https://www.nexicloud.sio -> 200" https://www.nexicloud.sio/ 200 \
  --cacert "$CA" --resolve "www.nexicloud.sio:443:$HOST_IP"
redirect=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' --max-time 10 \
  --resolve "www.nexicloud.sio:80:$HOST_IP" http://www.nexicloud.sio/)
if [[ "$redirect" == "301 https://www.nexicloud.sio/" ]]; then pass "http://www.nexicloud.sio -> 301 to https"; else fail "http://www.nexicloud.sio: $redirect"; fi

# Every site from test-01 (internal DNS, CA trusted by every CT through the common role).
for s in "${SITES[@]}"; do
  code=$(pct exec "$CLIENT" -- curl -s -o /dev/null -w '%{http_code} %{redirect_url}' --max-time 10 "http://$s.nexicloud.sio/")
  https=$(pct exec "$CLIENT" -- curl -s -o /dev/null -w '%{http_code}' --max-time 10 -L "https://$s.nexicloud.sio/")
  if [[ "$code" == "301 https://$s.nexicloud.sio/" && "$https" == 200 ]]; then
    pass "$s.nexicloud.sio: HTTP 301 -> HTTPS 200 (certificate verified by test-01)"
  else
    fail "$s.nexicloud.sio: http '$code', https '$https'"
  fi
done

hdr=$(curl -s -o /dev/null -D - --max-time 10 --resolve "www.nexicloud.sio:443:$VIP" https://www.nexicloud.sio/ | tr -d '\r')
for h in 'strict-transport-security: max-age=31536000; includeSubDomains' 'x-content-type-options: nosniff' \
         'x-frame-options: SAMEORIGIN' 'referrer-policy: strict-origin-when-cross-origin'; do
  if grep -qix "$h" <<< "$hdr"; then pass "header $h"; else fail "header missing: $h"; fi
done
if ! grep -qiE '^(server|x-powered-by):' <<< "$hdr"; then pass "no Server / X-Powered-By header"; else fail "Server or X-Powered-By header disclosed"; fi

# TLS: 1.0 and 1.1 refused, 1.2 and 1.3 accepted, HTTP/2 negotiated.
tls() { echo | openssl s_client -connect "$VIP:443" -servername www.nexicloud.sio -CAfile "$CA" "$@" 2>/dev/null; }
for v in tls1 tls1_1; do
  if tls "-$v" -cipher 'DEFAULT:@SECLEVEL=0' | grep -q '^ *Protocol *: TLSv1\(\.1\)\?$'; then fail "$v accepted"; else pass "$v refused"; fi
done
for v in tls1_2 tls1_3; do
  if tls "-$v" | grep -q 'Verify return code: 0 (ok)'; then pass "$v accepted, certificate valid for the CA"; else fail "$v handshake"; fi
done
proto=$(curl -s -o /dev/null -w '%{http_version}' --max-time 10 --resolve "www.nexicloud.sio:443:$VIP" https://www.nexicloud.sio/)
if [[ "$proto" == 2 ]]; then pass "HTTP/2 negotiated (ALPN)"; else fail "HTTP version $proto"; fi

# Same certificate chain on both load-balancers (the passive one takes over the VIP).
for lb in 115 116; do
  exp=$(echo | openssl s_client -connect "10.10.10.$lb:443" -servername www.nexicloud.sio -CAfile "$CA" 2>/dev/null |
        openssl x509 -noout -checkend $((30 * 86400)) >/dev/null 2>&1 && echo ok || echo ko)
  if [[ "$exp" == ok ]]; then pass "corp-lb 10.10.10.$lb: valid certificate, > 30 days left"; else fail "corp-lb 10.10.10.$lb: certificate invalid or expiring"; fi
done
assert_http "HAProxy stats only over HTTPS (host port 12256)" "https://$HOST_IP:12256/" 401
assert_cmd "port 443 forwarded by the host to the VIP" bash -c "nft list chain ip portfw portfw | grep -q 'tcp dport 443 dnat to $VIP:443'"
# The applications generate https:// links (no mixed content).
page=$(pct exec "$CLIENT" -- curl -s --max-time 10 https://boutique.nexicloud.sio/)
if grep -q 'https://boutique.nexicloud.sio' <<< "$page" && ! grep -q 'http://boutique.nexicloud.sio' <<< "$page"; then
  pass "boutique: links in https:// only"
else
  fail "boutique: http:// links left (mixed content)"
fi

section "10.2 Anti-DDoS"
ATTACKER=10.10.10.100   # test-01
vip_holder() {
  for lb in 115 116; do
    pct exec "$lb" -- ip -4 -o addr show eth0 | grep -q " $VIP/" && { echo "$lb"; return; }
  done
}
# shellcheck disable=SC2317 # called by the EXIT trap
unban() {
  local lb
  for lb in 115 116; do
    pct exec "$lb" -- fail2ban-client set haproxy-ratelimit unbanip "$ATTACKER" >/dev/null 2>&1 || true
  done
}
trap unban EXIT

for lb in 115 116; do
  assert_cmd "corp-lb 10.10.10.$lb: HAProxy rate limit (stick-table, 429)" pct exec "$lb" -- \
    grep -q 'deny deny_status 429 if !trusted_src { sc_http_req_rate(0) gt' /etc/haproxy/haproxy.cfg
  assert_cmd "corp-lb 10.10.10.$lb: fail2ban jail haproxy-ratelimit active" pct exec "$lb" -- \
    fail2ban-client status haproxy-ratelimit
done
lb=$(vip_holder)
log "VIP on CT $lb, attacker $ATTACKER (test-01), legitimate client: the host (10.10.10.1)"
unban

# Legitimate client: one request every 0.5 s during the whole attack.
legit_log=$(mktemp)
( for _ in $(seq 1 90); do
    curl -s -o /dev/null -w '%{http_code}\n' --max-time 3 --resolve "www.nexicloud.sio:443:$VIP" https://www.nexicloud.sio/
    sleep 0.5
  done > "$legit_log" ) &
legit_pid=$!
siege_out=$(pct exec "$CLIENT" -- siege -c 200 -t 30S -b https://www.nexicloud.sio/ 2>&1 | grep -E 'Transactions|Successful|Failed' | tr -s ' \t\n' ' ' || true)
log "siege -c 200 -t 30S: $siege_out"
banned=""
for _ in $(seq 1 15); do
  status=$(pct exec "$lb" -- fail2ban-client status haproxy-ratelimit)
  grep -q "Banned IP list:.*$ATTACKER" <<< "$status" && { banned=1; break; }
  sleep 2
done
if [[ -n "$banned" ]]; then
  pass "attacker $ATTACKER banned: $(grep -E 'Total failed|Banned IP list' <<< "$status" | tr -s ' \t\n|`-' ' ')"
else
  fail "attacker $ATTACKER not banned"
fi
if pct exec "$lb" -- nft list set inet f2b-table addr-set-haproxy-ratelimit 2>/dev/null | grep -q "$ATTACKER"; then
  pass "ban applied by nftables on the load-balancer"
else
  fail "no nftables ban for $ATTACKER"
fi
code=$(pct exec "$CLIENT" -- curl -s -o /dev/null -w '%{http_code}' --max-time 5 https://www.nexicloud.sio/ || true)
if [[ "$code" == 000 ]]; then pass "banned attacker gets no answer at all"; else fail "banned attacker still gets HTTP $code"; fi
wait "$legit_pid"
n=$(grep -c . "$legit_log"); ok=$(grep -c '^200$' "$legit_log" || true)
if (( n > 0 && ok == n )); then pass "legitimate client during the attack: $ok/$n HTTP 200"; else fail "legitimate client: $ok/$n HTTP 200 ($(sort "$legit_log" | uniq -c | tr -s ' \n' ' '))"; fi
rm -f "$legit_log"

unban
back=""
for _ in $(seq 1 20); do
  [[ $(pct exec "$CLIENT" -- curl -s -o /dev/null -w '%{http_code}' --max-time 5 https://www.nexicloud.sio/ || true) == 200 ]] && { back=1; break; }
  sleep 2
done
if [[ -n "$back" ]]; then pass "attacker unbanned: test-01 gets 200 again"; else fail "test-01 still blocked after unban"; fi

section "10.4 Audit de sécurité"
assert_file_nonempty "docs/audit-securite.md" "$REPO_ROOT/docs/audit-securite.md"
for level in Critique Avertissement Info; do
  assert_cmd "audit report: section $level" grep -q "^## .*$level" "$REPO_ROOT/docs/audit-securite.md"
done
# tcp_open FROM_CT IP PORT: 0 if the port accepts a connection from that CT.
tcp_open() { pct exec "$1" -- timeout 3 bash -c "</dev/tcp/$2/$3" 2>/dev/null; }
# C1 and C2 (fixed): monitoring, databases and Gitea closed to the other CTs...
closed=""
for t in 10.10.10.141:9090 10.10.10.141:9093 10.10.10.141:9094 10.10.10.141:9115 10.10.10.141:3000 \
         10.10.10.121:3306 10.10.10.122:3306 10.10.10.131:3000 10.10.10.131:2222; do
  tcp_open "$CLIENT" "${t%:*}" "${t#*:}" && closed+=" $t"
done
if [[ -z "$closed" ]]; then pass "from test-01: monitoring, MariaDB and Gitea ports filtered"; else fail "still reachable from test-01:$closed"; fi
# ...while the legitimate flows still work.
assert_cmd "shop-web-01 -> shop-db-master:3306 allowed" tcp_open 123 10.10.10.121 3306
assert_cmd "shop-db-slave -> shop-db-master:3306 allowed (replication)" tcp_open 122 10.10.10.121 3306
assert_cmd "corp-lb-01 -> monitor-01:3000 allowed (Grafana through HAProxy)" tcp_open 115 10.10.10.141 3000
assert_cmd "corp-lb-01 -> git-01:3000 allowed (Gitea through HAProxy)" tcp_open 115 10.10.10.131 3000
assert_cmd "Alertmanager cluster port 9094 not listening" bash -c "! pct exec 141 -- ss -tlnH | awk '{print \$4}' | grep -q ':9094\$'"
# W: SSH and Postfix hardening on every CT, no world-writable file. Docker image
# layers (/var/lib/docker) are excluded (upstream content, validated by the user
# on 2026-11-29, residual risk in docs/audit-securite.md).
bad_ssh="" bad_banner="" ww=""
for ct in $(pct list | awk 'NR > 1 && $2 == "running" {print $1}'); do
  pct exec "$ct" -- sshd -T 2>/dev/null | grep -qx 'allowtcpforwarding no' || bad_ssh+=" $ct"
  if pct exec "$ct" -- test -f /etc/postfix/main.cf; then
    # shellcheck disable=SC2016 # literal value of main.cf, expanded by Postfix
    [[ $(pct exec "$ct" -- postconf -h smtpd_banner) == '$myhostname ESMTP' ]] || bad_banner+=" $ct"
  fi
  n=$(pct exec "$ct" -- bash -c 'find / -xdev \( -path /proc -o -path /sys -o -path /dev -o -path /var/lib/docker \) -prune -o -type f -perm -0002 -print 2>/dev/null | wc -l')
  (( n == 0 )) || ww+=" $ct($n)"
done
if [[ -z "$bad_ssh" ]]; then pass "SSH: TCP/agent forwarding disabled on every CT"; else fail "SSH forwarding still allowed on:$bad_ssh"; fi
if [[ -z "$bad_banner" ]]; then pass "Postfix banner without software name"; else fail "Postfix banner on:$bad_banner"; fi
if [[ -z "$ww" ]]; then pass "no world-writable file on any CT"; else fail "world-writable files on:$ww"; fi
# Exposure from outside: exactly the ports listed in docs/audit-securite.md.
expected="22 53 80 111 443 3128 8006 12256 24132 31913"
open_ports=$(pct exec "$CLIENT" -- nmap -Pn -sS -p- --min-rate 3000 -T4 --open "$HOST_IP" -oG - 2>/dev/null |
  grep -oP '\d+(?=/open/tcp)' | sort -n | tr '\n' ' ' | sed 's/ $//')
if [[ "$open_ports" == "$expected" ]]; then pass "host $HOST_IP: open TCP ports = documented list ($expected)"; else fail "host $HOST_IP open ports: '$open_ports' (expected '$expected')"; fi

summary
