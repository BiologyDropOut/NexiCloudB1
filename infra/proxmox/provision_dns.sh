#!/usr/bin/env bash
# Create dns-01 (CTID 101) and configure Unbound (task 2.1).
# Idempotent: the CT is created once, the config is pushed and Unbound is
# restarted only when the file changed. Superseded by the Ansible role
# `unbound` in task 3.3.
set -euo pipefail

CTID=101
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CONF_SRC="$REPO_ROOT/infra/proxmox/files/dns-01/nexicloud.conf"
CONF_DST="/etc/unbound/unbound.conf.d/nexicloud.conf"

# pct exec forwards the host locale, which the CT does not have (perl warnings).
export LC_ALL=C
unset LANG LANGUAGE

log() { printf '[provision_dns] %s\n' "$*"; }

"$REPO_ROOT/infra/proxmox/create_ct.sh" "$CTID" dns-01 256 4

# Wait for the CT network to be ready after a fresh start.
for _ in $(seq 1 30); do
  pct exec "$CTID" -- ping -c1 -W1 1.1.1.1 >/dev/null 2>&1 && break
  sleep 1
done

if ! pct exec "$CTID" -- dpkg -s unbound >/dev/null 2>&1; then
  log "installing unbound"
  pct exec "$CTID" -- bash -c 'apt-get -qq update && DEBIAN_FRONTEND=noninteractive apt-get -qq install -y unbound dnsutils >/dev/null'
fi

current=$(pct exec "$CTID" -- sha256sum "$CONF_DST" 2>/dev/null | awk '{print $1}' || true)
wanted=$(sha256sum "$CONF_SRC" | awk '{print $1}')
if [[ "$current" != "$wanted" ]]; then
  pct push "$CTID" "$CONF_SRC" "$CONF_DST" --perms 0644
  pct exec "$CTID" -- unbound-checkconf
  pct exec "$CTID" -- systemctl restart unbound
  log "configuration updated, unbound restarted"
else
  log "configuration unchanged"
fi
pct exec "$CTID" -- systemctl enable --quiet unbound
pct exec "$CTID" -- systemctl is-active --quiet unbound
log "unbound active on 10.10.10.$CTID"
