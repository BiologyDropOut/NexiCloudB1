#!/usr/bin/env bash
# Phase 1: network.
set -euo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

section "1.1 Plan d'adressage"
plan="$REPO_ROOT/docs/ip-plan.md"
tasks="$REPO_ROOT/TASKS.md"
assert_file_nonempty "docs/ip-plan.md exists" "$plan"
assert_cmd "plan defines internal network 10.10.10.0/24" grep -qF '10.10.10.0/24' "$plan"
assert_cmd "plan defines gateway 10.10.10.1" grep -qF '10.10.10.1`' "$plan"

# Every CTID cited in TASKS.md ("CTID 101", "CTID 111-113") must have a row
# "| <ctid> | `<hostname>` | 10.10.10.<ctid> |" in the plan.
mapfile -t ctids < <(grep -oE 'CTID [0-9]{3}(-[0-9]{3})?' "$tasks" | awk '{print $2}' | while IFS=- read -r a b; do
  seq "$a" "${b:-$a}"
done | sort -un)
(( ${#ctids[@]} > 0 )) || fail "no CTID found in TASKS.md"
for id in "${ctids[@]}"; do
  assert_cmd "CTID $id listed with IP 10.10.10.$id" grep -qE "^\| $id \| \`[a-z0-9-]+\` \| 10\.10\.10\.$id \|" "$plan"
done

# Every hostname cited in TASKS.md ("dns-01", "corp-web-01..03", "shop-db-master").
# shellcheck disable=SC2016 # literal backticks, not a command substitution
mapfile -t hosts < <(grep -oE '`[a-z]+(-[a-z]+)*-([0-9]{2}(\.\.[0-9]{2})?|master|slave)`' "$tasks" | tr -d '`' | while read -r h; do
  if [[ "$h" =~ ^(.+)-([0-9]{2})\.\.([0-9]{2})$ ]]; then
    for n in $(seq -w "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"); do echo "${BASH_REMATCH[1]}-$n"; done
  else
    echo "$h"
  fi
done | sort -u)
for h in "${hosts[@]}"; do
  assert_cmd "hostname $h listed" grep -qE "^\| [0-9]{3} \| \`$h\` \|" "$plan"
done

assert_cmd "plan lists exposed host ports" grep -q "Ports exposés sur le host" "$plan"
assert_cmd "VIP 10.10.10.110 documented" grep -qF '10.10.10.110' "$plan"

section "1.2 Bridge interne vmbr1 et NAT"
assert_cmd "vmbr1 exists and is administratively UP" \
  bash -c "ip -o link show vmbr1 | grep -q '[<,]UP[,>]'"
assert_cmd "vmbr1 has 10.10.10.1/24" bash -c "ip -br addr show vmbr1 | grep -qw '10.10.10.1/24'"
assert_cmd "vmbr1 is declared in /etc/network/interfaces (persistent)" grep -qx 'auto vmbr1' /etc/network/interfaces
assert_cmd "IP forwarding active" bash -c "[[ \$(sysctl -n net.ipv4.ip_forward) == 1 ]]"
assert_cmd "IP forwarding persistent" grep -rqs '^net.ipv4.ip_forward *= *1' /etc/sysctl.d/ /etc/sysctl.conf
assert_cmd "MASQUERADE 10.10.10.0/24 -> vmbr0 in table ip portfw" \
  bash -c "nft list chain ip portfw postrouting | grep -q 'ip saddr 10.10.10.0/24 oifname \"vmbr0\" masquerade'"
assert_cmd "nft-portfw.service enabled (rules survive reboot)" systemctl is-enabled --quiet nft-portfw.service
# Pre-existing rules must still be there (Tailscale chains) and WAN untouched.
for chain in ts-input ts-forward ts-postrouting; do
  assert_cmd "pre-existing iptables chain $chain still present" bash -c "iptables-save | grep -q '^:$chain '"
done
assert_cmd "vmbr0 still 192.168.1.222/24" bash -c "ip -br addr show vmbr0 | grep -qw '192.168.1.222/24'"
assert_cmd "default route still via vmbr0" bash -c "ip route show default | grep -q 'dev vmbr0'"

summary
