#!/usr/bin/env bash
# NexiCloud logical backups, run on the Proxmox host by systemd timers (task 9.1).
# Installed as /usr/local/sbin/nexicloud-backup by infra/proxmox/setup_backup.sh.
#
#   nexicloud-backup db        mariadb-dump of the shop from the REPLICA (daily)
#   nexicloud-backup binlogs   rotate and archive the PRIMARY binlogs (every 15 min)
#   nexicloud-backup files     archive of the shared WordPress uploads (daily)
#   nexicloud-backup metrics   Prometheus textfile metrics (called by the others)
#
# The CT disks themselves are saved by the vzdump jobs (setup_backup.sh).
# Commands run in the CTs with `pct exec` as root: MariaDB authenticates root
# through the unix socket, so no database password is stored on the host.
set -euo pipefail

CONF=/etc/default/nexicloud-backup
# shellcheck source=/dev/null
[[ -r "$CONF" ]] && source "$CONF"
BACKUP_ROOT=${BACKUP_ROOT:-/mnt/pve-backup}
DB_PRIMARY_CT=${DB_PRIMARY_CT:-121}
DB_REPLICA_CT=${DB_REPLICA_CT:-122}
DB_NAME=${DB_NAME:-wordpress}
UPLOADS_DIR=${UPLOADS_DIR:-/srv/nexicloud/shop-uploads}
KEEP_DAYS=${KEEP_DAYS:-7}
TEXTFILE_DIR=${TEXTFILE_DIR:-/var/lib/prometheus/node-exporter}

DUMP_DIR="$BACKUP_ROOT/nexicloud/mysql/dumps"
BINLOG_DIR="$BACKUP_ROOT/nexicloud/mysql/binlogs"
FILES_DIR="$BACKUP_ROOT/nexicloud/files"

log() { printf '[nexicloud-backup] %s\n' "$*"; }
die() { printf '[nexicloud-backup] ERROR: %s\n' "$*" >&2; exit 1; }

# Refuse to write on / if the backup disk is not mounted.
mountpoint -q "$BACKUP_ROOT" || die "$BACKUP_ROOT is not mounted"
install -d -m 0700 "$DUMP_DIR" "$BINLOG_DIR" "$FILES_DIR"

sql() { pct exec "$1" -- mariadb -N -B -e "$2"; }

backup_db() {
  local ts out tmp
  ts=$(date +%Y%m%d-%H%M%S)
  out="$DUMP_DIR/$DB_NAME-$ts.sql.zst"
  tmp="$out.part"
  # --dump-slave=2 --gtid: stops the replica SQL thread during the dump and
  # writes the primary GTID position as a comment (start of the binlog replay).
  pct exec "$DB_REPLICA_CT" -- mariadb-dump --single-transaction --dump-slave=2 --gtid \
      --routines --events --triggers --databases "$DB_NAME" | zstd -q -T0 -o "$tmp"
  zstd -q -t "$tmp"
  zstdcat "$tmp" | tail -n 1 | grep -q '^-- Dump completed' || die "incomplete dump $tmp"
  mv "$tmp" "$out"
  find "$DUMP_DIR" -name "$DB_NAME-*.sql.zst" -mtime +"$KEEP_DAYS" -delete
  log "dump $(basename "$out") ($(du -h "$out" | cut -f1))"
}

backup_binlogs() {
  local f n=0 logs
  # Close the current binlog so that at most 15 min of transactions are only
  # on the primary, then copy every closed file not archived yet.
  sql "$DB_PRIMARY_CT" "FLUSH BINARY LOGS"
  logs=$(sql "$DB_PRIMARY_CT" "SHOW BINARY LOGS" | awk '{print $1}')
  while read -r f; do
    [[ -s "$BINLOG_DIR/$f" ]] && continue
    pct pull "$DB_PRIMARY_CT" "/var/log/mysql/$f" "$BINLOG_DIR/$f.part"
    mv "$BINLOG_DIR/$f.part" "$BINLOG_DIR/$f"
    n=$((n + 1))
  done < <(head -n -1 <<< "$logs")
  # One day more than the dumps: the oldest dump can always be replayed forward.
  find "$BINLOG_DIR" -name 'mariadb-bin.*' -mtime +"$((KEEP_DAYS + 1))" -delete
  log "binlogs: $n new file(s) archived, last active $(tail -n 1 <<< "$logs")"
}

backup_files() {
  local out
  out="$FILES_DIR/shop-uploads-$(date +%Y%m%d-%H%M%S).tar.zst"
  tar -C "$(dirname "$UPLOADS_DIR")" -cf - "$(basename "$UPLOADS_DIR")" | zstd -q -T0 -o "$out.part"
  mv "$out.part" "$out"
  find "$FILES_DIR" -name 'shop-uploads-*.tar.zst' -mtime +"$KEEP_DAYS" -delete
  log "uploads $(basename "$out") ($(du -h "$out" | cut -f1))"
}

# Age of the newest file of each kind, read by Prometheus (rules BackupTooOld and
# BinlogArchiveLate). The free space of the disk is covered by DiskSpaceLow.
write_metrics() {
  local tmp="$TEXTFILE_DIR/nexicloud_backup.prom.$$" kind pattern dir newest
  [[ -d "$TEXTFILE_DIR" ]] || return 0
  {
    echo '# HELP nexicloud_backup_last_timestamp_seconds mtime of the newest backup file.'
    echo '# TYPE nexicloud_backup_last_timestamp_seconds gauge'
    for kind in db binlogs files; do
      case $kind in
        db)      dir=$DUMP_DIR    pattern="$DB_NAME-*.sql.zst" ;;
        binlogs) dir=$BINLOG_DIR  pattern='mariadb-bin.*' ;;
        files)   dir=$FILES_DIR   pattern='shop-uploads-*.tar.zst' ;;
      esac
      newest=$(find "$dir" -name "$pattern" ! -name '*.part' -printf '%T@\n' | sort -n | tail -n 1)
      [[ -n "$newest" ]] && printf 'nexicloud_backup_last_timestamp_seconds{kind="%s"} %.0f\n' "$kind" "$newest"
    done
    # vzdump archives are named vzdump-lxc-<vmid>-<date>.tar.zst (the newest per CT is kept).
    find "$BACKUP_ROOT/dump" -name 'vzdump-lxc-*.tar.zst' -printf '%T@ %f\n' 2>/dev/null |
      awk '{split($2, a, "-"); if ($1 > last[a[3]]) last[a[3]] = $1}
           END {for (v in last) printf "nexicloud_backup_last_timestamp_seconds{kind=\"vzdump\",vmid=\"%s\"} %.0f\n", v, last[v]}' | sort
  } > "$tmp"
  mv "$tmp" "$TEXTFILE_DIR/nexicloud_backup.prom"
}

case "${1:-}" in
  db)      backup_db ;;
  binlogs) backup_binlogs ;;
  files)   backup_files ;;
  metrics) ;;
  *)       die "usage: $0 db|binlogs|files|metrics" ;;
esac
write_metrics
