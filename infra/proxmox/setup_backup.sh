#!/usr/bin/env bash
# Backup policy of the PoC (task 9.1). Idempotent, run as root on the host.
#
#  - vzdump jobs (snapshot mode, zstd) to the "backup" storage (/dev/sdb):
#      nexicloud-critical : shop databases, Gitea, Passbolt, 7 daily backups kept;
#      nexicloud-standard : the other CTs, 3 backups kept (disk budget, see
#                           docs/runbooks/sauvegarde-restauration.md);
#      test-01 (100) and restore-tmp (149) are not backed up;
#      repeat-missed: a run missed while the node was off starts at next boot.
#  - nexicloud-backup (files/backup/nexicloud-backup.sh) and its timers:
#      daily mariadb-dump from the replica, binlog archive every 15 min,
#      daily archive of the shared uploads (bind mount, skipped by vzdump).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
STORAGE=backup
MOUNT=/mnt/pve-backup
CRITICAL=103,121,122,131
STANDARD=101,102,111,112,113,114,115,116,123,124,132,133,141,142

log() { printf '[setup_backup] %s\n' "$*"; }
die() { printf '[setup_backup] ERROR: %s\n' "$*" >&2; exit 1; }

mountpoint -q "$MOUNT" || die "$MOUNT is not mounted"
pvesm status --storage "$STORAGE" >/dev/null 2>&1 || die "storage $STORAGE missing"

# install_file <src> <dest> <mode>: returns 0 if the file changed.
install_file() {
  if ! cmp -s "$1" "$2"; then install -m "$3" "$1" "$2"; log "installed $2"; return 0; fi
  return 1
}

# --- vzdump jobs (cluster-wide config in /etc/pve/jobs.cfg) ---
# vzdump_job <id> <schedule> <vmids> <prune> <comment>
vzdump_job() {
  local id=$1 args
  args=(--schedule "$2" --vmid "$3" --prune-backups "$4" --comment "$5"
        --storage "$STORAGE" --mode snapshot --compress zstd --enabled 1
        --notes-template '{{guestname}}' --repeat-missed 1)
  if pvesh get "/cluster/backup/$id" --output-format json >/dev/null 2>&1; then
    local cur
    cur=$(pvesh get "/cluster/backup/$id" --output-format json)
    if [[ $(jq -r '[.schedule, .vmid, (."prune-backups" | to_entries | map("\(.key)=\(.value)") | join(",")), .storage,
                    (."repeat-missed" // 0 | tostring)] | join("|")' <<< "$cur") \
          != "$2|$3|$4|$STORAGE|1" ]]; then
      pvesh set "/cluster/backup/$id" "${args[@]}"
      log "vzdump job $id updated"
    fi
  else
    pvesh create /cluster/backup --id "$id" "${args[@]}"
    log "vzdump job $id created"
  fi
}
vzdump_job nexicloud-critical "01:00" "$CRITICAL" "keep-daily=7" \
  "NexiCloud: databases and Gitea, 7 days (task 9.1)"
vzdump_job nexicloud-standard "01:30" "$STANDARD" "keep-last=3" \
  "NexiCloud: other CTs, 3 backups (task 9.1)"

# --- logical backups ---
changed=0
install_file "$REPO_ROOT/infra/proxmox/files/backup/nexicloud-backup.sh" /usr/local/sbin/nexicloud-backup 0755 || true
for unit in "$REPO_ROOT"/infra/proxmox/files/backup/*.service "$REPO_ROOT"/infra/proxmox/files/backup/*.timer; do
  install_file "$unit" "/etc/systemd/system/$(basename "$unit")" 0644 && changed=1
done
(( changed )) && systemctl daemon-reload
for timer in nexicloud-backup-db nexicloud-backup-binlogs nexicloud-backup-files; do
  systemctl enable --now --quiet "$timer.timer"
done
systemctl list-timers 'nexicloud-backup-*' --no-pager | sed 's/^/[setup_backup] /'
