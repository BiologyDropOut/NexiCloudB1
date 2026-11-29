#!/usr/bin/env bash
# Phase 9: backups.
# 9.1 only reads the backup state. 9.2 takes a fresh dump, restores it in a
# temporary CT (restore-tmp, 149), replays the archived binlogs on top of it
# (point-in-time recovery), then destroys the CT (trap, always).
set -euo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

MASTER=121 TMP=149 TMP_NAME=restore-tmp
ROOT=/mnt/pve-backup
DUMPS="$ROOT/nexicloud/mysql/dumps" BINLOGS="$ROOT/nexicloud/mysql/binlogs" FILES="$ROOT/nexicloud/files"
CRITICAL=103,121,122,131
STANDARD=101,102,111,112,113,114,115,116,123,124,132,133,141,142
PROM="http://10.10.10.141:9090/api/v1"
DAY=$((26 * 3600))

now=$(date +%s)
age() { echo $(( now - $(stat -c %Y "$1") )); }
newest() { find "$1" -maxdepth 1 -name "$2" ! -name '*.part' -printf '%T@ %p\n' | sort -n | tail -n 1 | cut -d' ' -f2; }
promq() { curl -s --max-time 10 --data-urlencode "query=$1" "$PROM/query"; }

section "9.1 Politique de sauvegarde"
assert_cmd "backup disk mounted on $ROOT" mountpoint -q "$ROOT"
assert_cmd "storage 'backup' active, is_mountpoint=yes" bash -c \
  "pvesm status --storage backup | grep -q active && grep -A5 '^dir: backup' /etc/pve/storage.cfg | grep -q 'is_mountpoint yes'"

# shellcheck disable=SC2317 # called through assert_cmd
job_is() {  # job_is <id> <vmids> <prune>
  local j
  j=$(pvesh get "/cluster/backup/$1" --output-format json 2>/dev/null) || return 1
  [[ $(jq -r '[.enabled // 1, .mode, .compress, .storage, .vmid,
      (."prune-backups" | to_entries | map("\(.key)=\(.value)") | join(","))] | join("|")' <<< "$j") \
      == "1|snapshot|zstd|backup|$2|$3" ]]
}
assert_cmd "vzdump job nexicloud-critical: $CRITICAL, snapshot, zstd, keep-daily=7" job_is nexicloud-critical "$CRITICAL" keep-daily=7
assert_cmd "vzdump job nexicloud-standard: other CTs, keep-last=3" job_is nexicloud-standard "$STANDARD" keep-last=3

# Every CT of the PoC except the test ones is in exactly one job.
all=$(pct list | awk 'NR > 1 && $1 != 100 && $1 != 149 {print $1}' | sort)
jobs=$(tr ',' '\n' <<< "$CRITICAL,$STANDARD" | sort)
if [[ "$all" == "$jobs" ]]; then pass "every CT (except test-01) is in a vzdump job"; else fail "CTs not covered: $(comm -23 <(echo "$all") <(echo "$jobs") | tr '\n' ' ')"; fi

old=""
for ct in $jobs; do
  f=$(newest "$ROOT/dump" "vzdump-lxc-$ct-*.tar.zst")
  if [[ -z "$f" ]] || (( $(age "$f") > DAY )) || ! grep -q 'INFO: Finished Backup' "${f%.tar.zst}.log"; then old+=" $ct"; fi
done
if [[ -z "$old" ]]; then pass "successful vzdump archive < 26 h for all $(wc -w <<< "$jobs") CTs"; else fail "no recent vzdump archive for:$old"; fi

for t in db binlogs files; do
  assert_cmd "timer nexicloud-backup-$t active" systemctl is-active --quiet "nexicloud-backup-$t.timer"
done

dump=$(newest "$DUMPS" 'wordpress-*.sql.zst')
if [[ -n "$dump" ]] && (( $(age "$dump") < DAY )) && zstdcat "$dump" | tail -n 1 | grep -q '^-- Dump completed'; then
  pass "mariadb-dump < 26 h, complete: $(basename "$dump")"
else
  fail "no complete mariadb-dump < 26 h"
fi
header=$( { zstdcat "$dump" 2>/dev/null || true; } | head -n 40)
if grep -q 'dump-slave' <<< "$header"; then pass "dump taken from the replica (--dump-slave)"; else fail "dump not taken from the replica"; fi

# All closed binlogs of the primary are archived, the newest one < 45 min.
closed=$(pct exec "$MASTER" -- mariadb -N -B -e 'SHOW BINARY LOGS' | awk '{print $1}' | head -n -1)
missing=""
for b in $closed; do [[ -s "$BINLOGS/$b" ]] || missing+=" $b"; done
last=$(newest "$BINLOGS" 'mariadb-bin.*')
if [[ -z "$missing" && -n "$last" ]] && (( $(age "$last") < 45 * 60 )); then
  pass "all $(wc -w <<< "$closed") closed binlogs of the primary archived, newest $(( $(age "$last") / 60 )) min ago"
else
  fail "binlog archive incomplete or late (missing:${missing:- none})"
fi

up=$(newest "$FILES" 'shop-uploads-*.tar.zst')
if [[ -n "$up" ]] && (( $(age "$up") < DAY )) && zstd -q -t "$up"; then pass "uploads archive < 26 h: $(basename "$up")"; else fail "no uploads archive < 26 h"; fi

n=$(promq 'count(nexicloud_backup_last_timestamp_seconds)' | jq -r '.data.result[0].value[1] // 0')
if (( n >= 3 )); then pass "backup ages collected by Prometheus ($n series)"; else fail "backup metrics missing in Prometheus"; fi
for rule in BackupTooOld BinlogArchiveLate; do
  assert_cmd "rule $rule loaded" bash -c "curl -s '$PROM/rules' | jq -e '.data.groups[].rules[] | select(.name == \"$rule\")' >/dev/null"
done
assert_file_nonempty "runbook docs/runbooks/sauvegarde-restauration.md" "$REPO_ROOT/docs/runbooks/sauvegarde-restauration.md"

section "9.2 Test de restauration"
# shellcheck disable=SC2317 # called by the EXIT trap
cleanup() {
  pct exec "$MASTER" -- mariadb wordpress -e "DROP TABLE IF EXISTS nc_pitr_probe" 2>/dev/null || true
  # Only ever destroy the temporary restore CT.
  if pct config "$TMP" 2>/dev/null | grep -q "^hostname: $TMP_NAME$"; then
    pct stop "$TMP" >/dev/null 2>&1 || true
    pct destroy "$TMP" --purge >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT
if pct status "$TMP" >/dev/null 2>&1; then
  pct config "$TMP" | grep -q "^hostname: $TMP_NAME$" || { fail "CTID $TMP exists and is not $TMP_NAME"; summary; }
  cleanup
fi

# "The last dump": take one now, so that production has not moved since.
systemctl start nexicloud-backup-db.service
dump=$(newest "$DUMPS" 'wordpress-*.sql.zst')
log "dump: $(basename "$dump")"

"$REPO_ROOT/infra/proxmox/create_ct.sh" "$TMP" "$TMP_NAME" 512 8 >/dev/null
# shellcheck disable=SC2016 # expanded in the CT
pct exec "$TMP" -- bash -c 'for _ in $(seq 30); do getent hosts deb.debian.org >/dev/null && break; sleep 1; done
  export LC_ALL=C; apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends mariadb-server >/dev/null' ||
  { fail "mariadb-server not installed in $TMP_NAME (apt)"; summary; }
if zstdcat "$dump" | pct exec "$TMP" -- mariadb; then pass "dump restored in $TMP_NAME ($TMP)"; else fail "dump restore failed"; fi

# Business data compared with production (the primary).
count_sql="SELECT
  (SELECT COUNT(*) FROM wp_posts WHERE post_type = 'product'),
  (SELECT COUNT(*) FROM wp_wc_orders),
  (SELECT COUNT(*) FROM wp_posts WHERE post_type IN ('shop_order', 'shop_order_placehold')),
  (SELECT COUNT(*) FROM wp_users)"
prod=$(pct exec "$MASTER" -- mariadb -N -B wordpress -e "$count_sql")
rest=$(pct exec "$TMP" -- mariadb -N -B wordpress -e "$count_sql" 2>/dev/null || echo "none")
read -r p_prod o_prod _ u_prod <<< "$prod"
if [[ "$prod" == "$rest" ]]; then
  pass "restored = production: $p_prod products, $o_prod orders, $u_prod users"
else
  fail "restored ($rest) != production ($prod) [products orders legacy_orders users]"
fi

# Point-in-time recovery: replay the archived binlogs from the dump position.
gtid=$(zstdcat "$dump" | grep -oP "SET GLOBAL gtid_slave_pos='\K[^']+" | tail -n 1)
marker="pitr-$(date +%s%N)"
# The table itself is created after the dump: its DDL must be replayed too.
pct exec "$MASTER" -- mariadb wordpress -e \
  "CREATE TABLE IF NOT EXISTS nc_pitr_probe (id INT PRIMARY KEY AUTO_INCREMENT, v VARCHAR(64)); INSERT INTO nc_pitr_probe (v) VALUES ('$marker')"
systemctl start nexicloud-backup-binlogs.service
# mariadb-binlog is not installed on the host: the archive is pushed to the CT.
pct exec "$TMP" -- mkdir -p /root/binlogs
for f in "$BINLOGS"/mariadb-bin.[0-9]*; do pct push "$TMP" "$f" "/root/binlogs/$(basename "$f")"; done
if [[ -n "$gtid" ]] && pct exec "$TMP" -- bash -c \
     "mariadb-binlog --start-position='$gtid' --database=wordpress /root/binlogs/mariadb-bin.* | mariadb"; then
  seen=$(pct exec "$TMP" -- mariadb -N -B wordpress -e "SELECT COUNT(*) FROM nc_pitr_probe WHERE v = '$marker'")
  if [[ "$seen" == 1 ]]; then pass "PITR: binlogs replayed from GTID $gtid, row written after the dump recovered"; else fail "PITR: row written after the dump not recovered"; fi
else
  fail "PITR: binlog replay failed (GTID '${gtid:-none}')"
fi

cleanup
if pct status "$TMP" >/dev/null 2>&1; then fail "$TMP_NAME not destroyed"; else pass "$TMP_NAME ($TMP) destroyed"; fi

summary
