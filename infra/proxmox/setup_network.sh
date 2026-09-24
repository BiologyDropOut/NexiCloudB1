#!/usr/bin/env bash
# Create the internal bridge vmbr1 and the NAT towards vmbr0 (task 1.2).
#
# ⚠️ Changes the host network: run only after human validation (CLAUDE.md).
# Idempotent: an existing vmbr1 with the expected address is left untouched.
#
# Usage: setup_network.sh [--dry-run]
set -euo pipefail

BRIDGE="vmbr1"
BRIDGE_CIDR="10.10.10.1/24"
LAN_NET="10.10.10.0/24"
WAN_IF="vmbr0"
NODE="$(hostname)"
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PORTFW="$REPO_ROOT/infra/proxmox/nat/nft-portfw.sh"

dry_run=0
[[ "${1:-}" == "--dry-run" ]] && dry_run=1

log() { printf '[setup_network] %s\n' "$*"; }
run() {
  if (( dry_run )); then log "DRY-RUN: $*"; else "$@"; fi
}

# 1. Backup of the current configuration (also done in task 0.2).
backup_dir="$REPO_ROOT/backups"
stamp=$(date +%Y%m%d-%H%M%S)
run cp /etc/network/interfaces "$backup_dir/interfaces-$stamp"
if (( dry_run )); then
  log "DRY-RUN: iptables-save > $backup_dir/iptables-$stamp.rules"
else
  iptables-save > "$backup_dir/iptables-$stamp.rules"
  nft list ruleset > "$backup_dir/nft-ruleset-$stamp.nft"
fi

# 2. Bridge, through the Proxmox API so it appears in the GUI and is valid for
#    pct (/etc/network/interfaces is rewritten by PVE, then applied by ifreload).
current=$(pvesh get "/nodes/$NODE/network" --output-format json \
  | jq -r --arg b "$BRIDGE" '.[] | select(.iface == $b) | .cidr // ""')
if [[ -z "$current" ]]; then
  run pvesh create "/nodes/$NODE/network" --iface "$BRIDGE" --type bridge \
    --cidr "$BRIDGE_CIDR" --autostart 1 \
    --comments "NexiCloud PoC internal network"
  run pvesh set "/nodes/$NODE/network"   # apply pending changes (ifreload -a)
  log "$BRIDGE created with $BRIDGE_CIDR"
elif [[ "$current" == "$BRIDGE_CIDR" ]]; then
  log "$BRIDGE already configured with $BRIDGE_CIDR"
else
  log "$BRIDGE exists with $current (expected $BRIDGE_CIDR): not modified" >&2
  exit 1
fi

# 3. NAT (MASQUERADE) through the dedicated nftables table, without touching
#    any other rule (Tailscale, proxmox-firewall).
export PORTFW_WAN_IF="$WAN_IF" PORTFW_LAN_NETS="$LAN_NET"
run "$PORTFW" setup

# 4. Port forwards declared in the versioned list (idempotent: an existing rule
#    for the same destination is rewritten with the same host port).
while read -r proto dest_ip dest_port host_port _; do
  [[ -z "$proto" || "$proto" == \#* ]] && continue
  run "$PORTFW" -y add "$proto" "$dest_ip" "$dest_port" "$host_port"
done < "$REPO_ROOT/infra/proxmox/nat/port-forwards.list"

run "$PORTFW" apply
