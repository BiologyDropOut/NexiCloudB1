#!/usr/bin/env bash
# Host time synchronisation (task 3.2). CTs cannot run an NTP daemon (no
# CAP_SYS_TIME in LXC): they all use the host clock, synchronised by chrony.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$REPO_ROOT/infra/proxmox/files/chrony/nexicloud.conf"
DST="/etc/chrony/conf.d/nexicloud.conf"

if ! cmp -s "$SRC" "$DST"; then
  install -m 0644 "$SRC" "$DST"
  systemctl restart chrony
  echo "[setup_time] $DST installed, chrony restarted"
fi
# Correct a large offset immediately instead of slewing for hours.
chronyc -a 'burst 4/4' >/dev/null
sleep 5
chronyc -a makestep >/dev/null
chronyc tracking | grep -E '^(System time|Leap status)'
