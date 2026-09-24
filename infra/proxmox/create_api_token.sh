#!/usr/bin/env bash
# Create the pool, user and API token used by the automation (task 0.6).
#
# Idempotent: existing pool, user, token and ACLs are left as they are.
# The token secret is only shown by Proxmox at creation time: it is written to
# $TOKEN_FILE (mode 600, outside the Git repo) and never printed.
#
# Usage: create_api_token.sh [--rotate]
#   --rotate  delete and recreate the token (new secret)
set -euo pipefail

POOL="nexicloud"
USER_ID="agent@pve"
TOKEN_NAME="nexicloud"
TOKEN_ID="${USER_ID}!${TOKEN_NAME}"
NODE="$(hostname)"
TOKEN_FILE="${PVE_TOKEN_FILE:-/root/.config/nexicloud/pve-api-token.env}"

# path|role — PVEVMAdmin on the pool is the core right (TASKS.md 0.6). The
# others are the minimum needed to create CTs in that pool through the API.
ACLS=(
  "/pool/${POOL}|PVEVMAdmin,PVEPoolUser"    # create/manage CTs in the pool, list its members
  "/storage/local-lvm|PVEDatastoreUser"     # allocate CT root disks
  "/storage/local|PVEDatastoreUser"         # read LXC templates, write vzdump backups
  "/sdn/zones/localnetwork|PVESDNUser"      # attach CTs to vmbr0/vmbr1
  "/nodes/${NODE}|PVEAuditor"               # see the node (GET /nodes, status)
)

rotate=0
[[ "${1:-}" == "--rotate" ]] && rotate=1

log() { printf '[create_api_token] %s\n' "$*"; }

if ! pveum pool list --output-format json | jq -e --arg p "$POOL" '.[] | select(.poolid == $p)' >/dev/null; then
  pveum pool add "$POOL" --comment "PoC NexiCloud"
  log "pool $POOL created"
fi

if ! pveum user list --output-format json | jq -e --arg u "$USER_ID" '.[] | select(.userid == $u)' >/dev/null; then
  # No password: this account can only be used through its API token.
  pveum user add "$USER_ID" --comment "NexiCloud automation agent"
  log "user $USER_ID created"
fi

token_exists=0
if pveum user token list "$USER_ID" --output-format json | jq -e --arg t "$TOKEN_NAME" '.[] | select(.tokenid == $t)' >/dev/null; then
  token_exists=1
fi

if (( token_exists && rotate )); then
  pveum user token remove "$USER_ID" "$TOKEN_NAME"
  token_exists=0
  log "token $TOKEN_ID removed for rotation"
fi

if (( token_exists )) && [[ ! -s "$TOKEN_FILE" ]]; then
  log "token $TOKEN_ID exists but $TOKEN_FILE is missing: rerun with --rotate" >&2
  exit 1
fi

if (( ! token_exists )); then
  # Privilege separation: the token only has the ACLs granted to it below.
  secret=$(pveum user token add "$USER_ID" "$TOKEN_NAME" --privsep 1 \
    --comment "NexiCloud automation" --output-format json | jq -r '.value')
  install -d -m 700 "$(dirname "$TOKEN_FILE")"
  umask 077
  cat > "$TOKEN_FILE" <<EOF
# Proxmox API token for the NexiCloud PoC. Do not commit.
PVE_API_URL=https://127.0.0.1:8006/api2/json
PVE_TOKEN_ID=${TOKEN_ID}
PVE_TOKEN_SECRET=${secret}
EOF
  chmod 600 "$TOKEN_FILE"
  log "token $TOKEN_ID created, secret stored in $TOKEN_FILE"
fi

for entry in "${ACLS[@]}"; do
  path="${entry%%|*}"
  role="${entry##*|}"
  # With privsep, the token's rights are the intersection of its own ACLs and
  # the user's: both need the same entries.
  pveum acl modify "$path" --users "$USER_ID" --tokens "$TOKEN_ID" --roles "$role" --propagate 1
done
log "ACLs applied to $USER_ID and $TOKEN_ID: ${#ACLS[@]} entries"
