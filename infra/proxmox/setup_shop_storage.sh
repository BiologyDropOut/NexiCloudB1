#!/usr/bin/env bash
# Shared WordPress uploads for shop-web-01/02 (task 5.2). Idempotent.
#
# NFS is not available in unprivileged CTs (neither client nor server) and a
# two-way lsyncd is fragile. The uploads live in a host directory bind-mounted
# into both web CTs: both see the same files immediately.
# Consequences (docs/runbooks/shop.md): these CTs cannot be snapshotted, and
# the directory is backed up separately (phase 9, vzdump skips bind mounts).
set -euo pipefail

SRC=/srv/nexicloud/shop-uploads
DST=/var/www/boutique/wp-content/uploads
# www-data is UID/GID 33 in the CT, i.e. 100033 on the host (unprivileged).
HOST_UID=100033
CTIDS=(123 124)

log() { printf '[setup_shop_storage] %s\n' "$*"; }

install -d -m 0755 -o "$HOST_UID" -g "$HOST_UID" "$SRC"
for ct in "${CTIDS[@]}"; do
  if ! pct config "$ct" | grep -q "^mp0: $SRC,mp=$DST"; then
    pct set "$ct" --mp0 "$SRC,mp=$DST,backup=0"
    log "CT $ct: $SRC mounted on $DST"
    if pct status "$ct" | grep -q running; then pct reboot "$ct"; fi
  fi
done
log "shared uploads ready ($SRC)"
