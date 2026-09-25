#!/usr/bin/env bash
# Phase 2: DNS.
# shellcheck disable=SC2016 # backticks in grep patterns are literal Markdown
set -euo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

DNS=10.10.10.101
ZONE=nexicloud.sio
plan="$REPO_ROOT/docs/ip-plan.md"

q() { dig @"$DNS" +short +tries=1 +time=3 "$@" 2>/dev/null | head -n1; }

section "2.1 dns-01 avec Unbound"
assert_cmd "CT 101 (dns-01) is running" bash -c "pct status 101 | grep -q running"
assert_cmd "unbound is enabled and active in dns-01" \
  pct exec 101 -- bash -c 'systemctl is-enabled --quiet unbound && systemctl is-active --quiet unbound'

got=$(q "www.$ZONE")
if [[ "$got" == 10.10.10.110 ]]; then pass "www.$ZONE -> $got"; else fail "www.$ZONE -> '${got}' (expected 10.10.10.110)"; fi

# Every CT of the IP plan: A and PTR records.
while IFS='|' read -r _ _ host ip _; do
  host=$(tr -d ' `' <<< "$host"); ip=$(tr -d ' ' <<< "$ip")
  a=$(q "$host.$ZONE")
  ptr=$(q -x "$ip")
  if [[ "$a" == "$ip" && "$ptr" == "$host.$ZONE." ]]; then
    pass "$host.$ZONE <-> $ip (A + PTR)"
  else
    fail "$host.$ZONE <-> $ip (A='$a', PTR='$ptr')"
  fi
done < <(grep -E '^\| [0-9]{3} \| `[a-z0-9-]+` \| 10\.10\.10\.[0-9]+ \|' "$plan")

# Service names of the plan's DNS table.
while IFS='|' read -r _ name target _; do
  name=$(tr -d ' `' <<< "$name")
  ip=$(grep -oE '10\.10\.10\.[0-9]+' <<< "$target")
  got=$(q "$name.$ZONE")
  if [[ "$got" == "$ip" ]]; then pass "$name.$ZONE -> $got"; else fail "$name.$ZONE -> '$got' (expected $ip)"; fi
done < <(grep -E '^\| `(www|boutique|staging|git|ci|monitor)` \|' "$plan")

got=$(q debian.org)
if [[ "$got" =~ ^[0-9]+(\.[0-9]+){3}$ ]]; then pass "debian.org resolved via forwarding ($got)"; else fail "debian.org not resolved ('$got')"; fi
status=$(dig @"$DNS" +tries=1 +time=3 "unknown.$ZONE" | grep -oE 'status: [A-Z]+' || true)
if [[ "$status" == "status: NXDOMAIN" ]]; then pass "unknown name in $ZONE -> NXDOMAIN (no leak upstream)"; else fail "unknown name -> '$status'"; fi

# Expected value read from the plan (single source of truth).
want=$(grep -E '^\| `git` \|' "$plan" | grep -oE '10\.10\.10\.[0-9]+' | head -n1)
got=$(pct exec 100 -- dig @"$DNS" +short "git.$ZONE" 2>/dev/null | head -n1)
if [[ -n "$want" && "$got" == "$want" ]]; then pass "query from test-01 (internal network) answered (git -> $got)"; else fail "query from test-01: git -> '$got' (plan: '$want')"; fi

# Clients outside the trusted networks are refused: vmbr2 directly, and the
# Tailscale IP of the host (goes through the port 53 forward, source kept).
dns_status() { dig "$@" +tries=1 +time=3 2>/dev/null | grep -oE 'status: [A-Z]+' || true; }
status=$(dns_status @"$DNS" -b 172.16.1.1 "www.$ZONE")
if [[ "$status" == "status: REFUSED" ]]; then pass "query from 172.16.1.1 (vmbr2) REFUSED"; else fail "query from 172.16.1.1 -> '${status:-no answer}'"; fi
ts_ip=$(ip -4 -br addr show tailscale0 2>/dev/null | awk '{print $3}' | cut -d/ -f1 || true)
if [[ -n "$ts_ip" ]]; then
  status=$(dns_status @"$ts_ip" -b "$ts_ip" "www.$ZONE")
  if [[ "$status" == "status: REFUSED" ]]; then pass "query from Tailscale $ts_ip REFUSED"; else fail "query from Tailscale $ts_ip -> '${status:-no answer}'"; fi
fi
assert_cmd "Unbound ACL allows only localhost, 10.10.10.0/24 and 192.168.1.0/24" bash -c \
  "[[ \$(pct exec 101 -- grep -hE '^[[:space:]]*access-control:.* allow' /etc/unbound/unbound.conf.d/nexicloud.conf | awk '{print \$2}' | sort | tr '\n' ' ') == '10.10.10.0/24 127.0.0.0/8 192.168.1.0/24 ' ]]"
assert_cmd "no open resolver: 0.0.0.0/0 is refused" \
  pct exec 101 -- grep -qE '^[[:space:]]*access-control: 0\.0\.0\.0/0 refuse' /etc/unbound/unbound.conf.d/nexicloud.conf

section "2.1 bis Vue « maison » (192.168.1.0/24 via 192.168.1.222:53)"
# A query sent by the host to 192.168.1.222 keeps 192.168.1.222 as source:
# it is seen by dns-01 exactly like a home LAN client.
HOME_DNS=192.168.1.222
for proto in "" +tcp; do
  for name in www boutique git staging monitor; do
    got=$(dig @"$HOME_DNS" $proto +short +tries=1 +time=3 "$name.$ZONE" 2>/dev/null | head -n1)
    if [[ "$got" == "$HOME_DNS" ]]; then pass "home ${proto:-+udp}: $name.$ZONE -> $got"; else fail "home ${proto:-+udp}: $name.$ZONE -> '$got' (expected $HOME_DNS)"; fi
  done
done
for name in shop-db-master dns-01 ci; do
  status=$(dns_status @"$HOME_DNS" "$name.$ZONE")
  if [[ "$status" == "status: NXDOMAIN" ]]; then pass "home: internal name $name.$ZONE not disclosed (NXDOMAIN)"; else fail "home: $name.$ZONE -> '$status'"; fi
done
status=$(dns_status @"$HOME_DNS" -x 10.10.10.121)
if [[ "$status" == "status: NXDOMAIN" ]]; then pass "home: internal reverse zone not disclosed"; else fail "home: PTR 10.10.10.121 -> '$status'"; fi
got=$(dig @"$HOME_DNS" +short +tries=1 +time=3 debian.org 2>/dev/null | head -n1)
if [[ "$got" =~ ^[0-9]+(\.[0-9]+){3}$ ]]; then pass "home: recursion for external names (debian.org -> $got)"; else fail "home: debian.org -> '$got'"; fi
got=$(pct exec 100 -- dig @"$DNS" +short "www.$ZONE" 2>/dev/null | head -n1)
if [[ "$got" == 10.10.10.110 ]]; then pass "internal clients still get the internal view (www -> $got)"; else fail "internal view broken: www -> '$got'"; fi
for proto in udp tcp; do
  assert_cmd "host port 53/$proto forwarded to dns-01 only" \
    bash -c "nft list chain ip portfw portfw | grep -q '$proto dport 53 dnat to 10.10.10.101:53'"
done
assert_cmd "DNAT never applies to loopback (host local resolvers safe)" \
  bash -c "nft list chain ip portfw output | grep -q 'ip daddr != 127.0.0.0/8 jump portfw'"

summary
