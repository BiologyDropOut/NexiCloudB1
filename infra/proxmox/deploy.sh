#!/usr/bin/env bash
# Full deployment of the PoC from this repository (tasks 11.3 and 12.1).
# Idempotent: on a deployed node it changes nothing, on a node without the
# CTs it rebuilds everything. Run as root on the Proxmox host (make deploy).
#
# Prerequisites (README.md, "Prérequis"): Proxmox VE 9, the Debian 13 template,
# the vault password in /root/.config/nexicloud/vault_pass, the disk of the
# backups mounted on /mnt/pve-backup (declared in /etc/fstab).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
P="$REPO_ROOT/infra/proxmox"
VAULT_PASS=/root/.config/nexicloud/vault_pass
CONTROLLER=102

log() { printf '\n\e[1m[deploy] %s\e[0m\n' "$*"; }
die() { printf '[deploy] ERROR: %s\n' "$*" >&2; exit 1; }
ansible() { "$P/ansible.sh" "$@"; }

SECONDS=0
[[ $EUID -eq 0 ]] || die "run as root on the Proxmox host"
command -v pct >/dev/null || die "not a Proxmox VE host"
[[ -s "$VAULT_PASS" ]] || die "vault password missing: $VAULT_PASS (keep a copy outside the node)"
mountpoint -q /mnt/pve-backup || die "backup disk not mounted on /mnt/pve-backup (README, Prérequis)"

# The host network is a human validation point (CLAUDE.md): setup_network.sh
# only runs when asked (DEPLOY_NETWORK=1), unless vmbr1 and every port forward
# of nat/port-forwards.list are already in place.
network_ready() {
  ip -4 -o addr show vmbr1 2>/dev/null | grep -q ' 10.10.10.1/24 ' || return 1
  local rules proto ip port hport
  rules=$(nft list chain ip portfw portfw 2>/dev/null) || return 1
  while read -r proto ip port hport _; do
    [[ -z "$proto" || "$proto" == \#* ]] && continue
    grep -q "$proto dport $hport dnat to $ip:$port\$" <<< "$rules" || return 1
  done < "$P/nat/port-forwards.list"
}

log "1/9 Host: tools, time, network (vmbr1, NAT, port forwards), API token"
"$P/install_tools.sh"
"$P/setup_time.sh"
if network_ready; then
  echo "[deploy] vmbr1, NAT and port forwards already in place: network left untouched"
elif [[ "${DEPLOY_NETWORK:-0}" == 1 ]]; then
  "$P/setup_network.sh"
else
  die "the host network (vmbr1, NAT, port forwards) is missing or differs from nat/port-forwards.list.
Changing it needs a human validation (CLAUDE.md): check 'infra/proxmox/setup_network.sh --dry-run', then run DEPLOY_NETWORK=1 make deploy"
fi
"$P/create_api_token.sh"

# CTs that did not exist before this run: they get the root bootstrap (the
# common role disables root SSH afterwards, so it only works once).
new_cts=()
create() {  # create <ctid> <hostname> <ram> <disk> [options...]
  [[ -e "/etc/pve/lxc/$1.conf" ]] && return 0
  "$P/create_ct.sh" "$@"
  new_cts+=("$2")
}

log "2/9 DNS first (every other CT resolves through dns-01)"
read -r -a dns < <(awk '$2 == "dns-01"' "$P/cts.list")
create "${dns[@]}"

log "3/9 Ansible controller ansible-01"
"$P/bootstrap_ansible.sh"
pct exec "$CONTROLLER" -- test -s /home/nexiadmin/.vault_pass || {
  pct push "$CONTROLLER" "$VAULT_PASS" /home/nexiadmin/.vault_pass --perms 0600
  pct exec "$CONTROLLER" -- chown nexiadmin:nexiadmin /home/nexiadmin/.vault_pass
}

# prepare_new <hostname...>: wait for sshd, and forget the host key the kept
# controller may still have for this address (a recreated CT has a new one).
prepare_new() {
  local h ip
  for h in "$@"; do
    ip=$(awk -v h="$h" '$2 == h {print "10.10.10." $1}' "$P/cts.list")
    for _ in $(seq 1 60); do pct exec "$CONTROLLER" -- bash -c "</dev/tcp/$ip/22" 2>/dev/null && break; sleep 2; done
    pct exec "$CONTROLLER" -- su - nexiadmin -c "ssh-keygen -R $ip >/dev/null 2>&1; ssh-keygen -R $h >/dev/null 2>&1" || true
    # A recreated git-01 also has a new Gitea SSH key (shop code fetched by the controller).
    if [[ "$h" == git-01 ]]; then
      pct exec "$CONTROLLER" -- su - nexiadmin -c "ssh-keygen -R '[git.nexicloud.sio]:31913' >/dev/null 2>&1" || true
    fi
  done
}
# bootstrap_new <hostname...>: root bootstrap, see playbooks/bootstrap.yml.
# Only for CTs without the admin account yet: whether they were created by
# this run or by an interrupted one (root SSH is disabled afterwards).
bootstrap_new() {
  local h ctid todo=()
  for h in "$@"; do
    ctid=$(awk -v h="$h" '$2 == h {print $1}' "$P/cts.list")
    pct exec "$ctid" -- id nexiadmin >/dev/null 2>&1 || todo+=("$h")
  done
  echo "[deploy] root bootstrap needed for: ${todo[*]:-none}"
  (( ${#todo[@]} > 0 )) || return 0
  prepare_new "${todo[@]}"
  ansible ansible-playbook playbooks/bootstrap.yml --limit "$(IFS=,; echo "${todo[*]}")"
}

# dns-01 must answer before the other CTs are created: they resolve through
# it from their first apt update. Also re-run after an interrupted deployment.
# (dig +short prints its errors on stdout too: an IPv4 address is required.)
dns_ok() { dig +time=2 +tries=1 +short @10.10.10.101 deb.debian.org 2>/dev/null | grep -Eq '^[0-9]+(\.[0-9]+){3}$'; }
if ! dns_ok; then
  log "3b/9 Configuration of dns-01 first"
  bootstrap_new dns-01
  ansible ansible-playbook playbooks/site.yml --limit dns-01
  dns_ok || die "dns-01 does not resolve after its configuration"
fi

log "4/9 Containers (infra/proxmox/cts.list)"
while read -r ctid host ram disk opts; do
  [[ -z "$ctid" || "$ctid" == \#* || "$host" == dns-01 ]] && continue
  # shellcheck disable=SC2086 # options are words on purpose
  create "$ctid" "$host" "$ram" "$disk" $opts
done < "$P/cts.list"
"$P/setup_shop_storage.sh"

# A new primary starts again at mariadb-bin.000001: the archived binlogs of the
# previous one (same names) are moved aside, never mixed with the new ones.
binlogs=/mnt/pve-backup/nexicloud/mysql/binlogs
if [[ " ${new_cts[*]} " == *" shop-db-master "* ]] && [[ -n "$(ls -A "$binlogs" 2>/dev/null)" ]]; then
  mv "$binlogs" "$binlogs-before-$(date +%Y%m%d-%H%M%S)"
  echo "[deploy] new primary: previous binlog archive moved to $binlogs-before-*"
fi

log "5/9 Root bootstrap of the CTs not managed yet"
mapfile -t all_cts < <(awk '!/^#/ && NF && $2 != "dns-01" {print $2}' "$P/cts.list")
bootstrap_new "${all_cts[@]}"

log "6/9 Internal CA and host exporter"
"$P/create_ca.sh"
"$P/setup_host_monitoring.sh"

log "7/9 Configuration of every CT (ansible-playbook site.yml)"
ansible ansible-playbook playbooks/site.yml

log "8/9 Backups (vzdump jobs, dumps, binlogs, uploads)"
"$P/setup_backup.sh"

log "9/9 Done in $((SECONDS / 60)) min $((SECONDS % 60)) s. Check with: make test"
