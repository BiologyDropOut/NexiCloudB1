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

got=$(pct exec 100 -- dig @"$DNS" +short "git.$ZONE" 2>/dev/null | head -n1)
if [[ "$got" == 10.10.10.131 ]]; then pass "query from test-01 (internal network) answered"; else fail "query from test-01 -> '$got'"; fi

# Clients outside 10.10.10.0/24 are refused (source addresses of the host on
# the other networks, routed through vmbr1 without NAT).
for src in 192.168.1.222 172.16.1.1; do
  status=$(dig @"$DNS" -b "$src" +tries=1 +time=3 "www.$ZONE" 2>/dev/null | grep -oE 'status: [A-Z]+' || true)
  if [[ "$status" == "status: REFUSED" ]]; then pass "query from $src (outside) REFUSED"; else fail "query from $src -> '${status:-no answer}'"; fi
done
assert_cmd "DNS port 53 is not forwarded from the host" \
  bash -c "! nft list chain ip portfw portfw | grep -qE 'dport 53 '"

summary
