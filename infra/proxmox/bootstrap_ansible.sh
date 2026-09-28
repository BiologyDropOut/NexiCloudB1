#!/usr/bin/env bash
# Create the Ansible controller ansible-01 (CTID 102) and give it access to the
# managed CTs (task 3.1). Idempotent.
#
#   - the repo is bind-mounted read-only on /opt/nexicloud (single source of
#     truth, no Git credentials inside the CT);
#   - Ansible runs as "nexiadmin" with its own ed25519 key, generated in the CT
#     (the private key never leaves it);
#   - its public key is written to infra/proxmox/files/authorized_keys, which
#     create_ct.sh injects into every new CT, and appended to root's
#     authorized_keys of the CTs that already exist, for the first
#     (bootstrap) run. The common role then disables root SSH login.
set -euo pipefail

CTID=102
ADMIN_USER="nexiadmin"
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
KEYS_FILE="$REPO_ROOT/infra/proxmox/files/authorized_keys"
MOUNT_POINT="/opt/nexicloud"

export LC_ALL=C
unset LANG LANGUAGE
log() { printf '[bootstrap_ansible] %s\n' "$*"; }

# 1. CT with the repo mounted read-only (bind mounts are root@pam only).
if [[ ! -e "/etc/pve/lxc/$CTID.conf" ]]; then
  # Public resolver: dns-01 may not be configured yet (Ansible needs this CT).
  # The common role then points it to dns-01.
  "$REPO_ROOT/infra/proxmox/create_ct.sh" "$CTID" ansible-01 1024 8 --no-start --nameserver 1.1.1.1
fi
if ! pct config "$CTID" | grep -q "^mp0: $REPO_ROOT,mp=$MOUNT_POINT"; then
  pct set "$CTID" --mp0 "$REPO_ROOT,mp=$MOUNT_POINT,ro=1"
  log "repo bind-mounted read-only on $MOUNT_POINT"
  if pct status "$CTID" | grep -q running; then pct reboot "$CTID"; fi
fi
pct status "$CTID" | grep -q running || pct start "$CTID"
for _ in $(seq 1 30); do
  pct exec "$CTID" -- ping -c1 -W1 10.10.10.101 >/dev/null 2>&1 && break
  sleep 1
done

# 2. Toolchain and admin user on the controller.
if ! pct exec "$CTID" -- dpkg -s ansible ansible-lint sudo >/dev/null 2>&1; then
  log "installing ansible, ansible-lint, git, sudo"
  pct exec "$CTID" -- bash -c 'apt-get -qq update && DEBIAN_FRONTEND=noninteractive apt-get -qq install -y --no-install-recommends ansible ansible-lint git sudo openssh-client python3-apt >/dev/null'
fi
pct exec "$CTID" -- bash -s "$ADMIN_USER" "$MOUNT_POINT" <<'EOF'
set -euo pipefail
user=$1 mount=$2
id "$user" >/dev/null 2>&1 || useradd --create-home --shell /bin/bash --groups sudo "$user"
echo "$user ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/$user"
chmod 0440 "/etc/sudoers.d/$user"
home=$(getent passwd "$user" | cut -d: -f6)
if [[ ! -f "$home/.ssh/id_ed25519" ]]; then
  install -d -m 700 -o "$user" -g "$user" "$home/.ssh"
  su - "$user" -c "ssh-keygen -q -t ed25519 -N '' -C '$user@ansible-01' -f ~/.ssh/id_ed25519"
fi
# The mounted repo belongs to an unmapped UID: let git read it anyway.
su - "$user" -c "git config --global --get-all safe.directory | grep -qx '$mount' || git config --global --add safe.directory '$mount'"
EOF
controller_key=$(pct exec "$CTID" -- cat "/home/$ADMIN_USER/.ssh/id_ed25519.pub")

# 3. Versioned list of keys injected into new CTs.
host_key=$(cat /root/.ssh/id_rsa.pub)
wanted=$(printf '%s\n%s\n' "$host_key" "$controller_key")
if [[ ! -f "$KEYS_FILE" ]] || [[ "$(cat "$KEYS_FILE")" != "$wanted" ]]; then
  printf '%s\n' "$wanted" > "$KEYS_FILE"
  log "$KEYS_FILE updated"
fi

# 4. Bootstrap access to existing CTs (root, until the common role runs).
for conf in /etc/pve/lxc/*.conf; do
  id=$(basename "$conf" .conf)
  [[ "$id" == "$CTID" ]] && continue
  pct status "$id" | grep -q running || continue
  pct exec "$id" -- bash -c "grep -qxF '$controller_key' /root/.ssh/authorized_keys 2>/dev/null \
    || { mkdir -p /root/.ssh && echo '$controller_key' >> /root/.ssh/authorized_keys; }"
done
log "controller key authorised on existing CTs; ansible-01 ready"
