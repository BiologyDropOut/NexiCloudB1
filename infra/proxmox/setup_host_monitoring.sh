#!/usr/bin/env bash
# Node exporter on the Proxmox host (task 8.1): CLAUDE.md requires stopping
# when the node's free RAM drops under 15 %, so Prometheus must measure it.
# Listens on the internal bridge address only (not reachable from the LAN or
# the Internet). Idempotent.
set -euo pipefail

LISTEN="10.10.10.1:9100"
DEFAULTS=/etc/default/prometheus-node-exporter
WANTED="# Managed by infra/proxmox/setup_host_monitoring.sh
ARGS=\"--web.listen-address=$LISTEN\""

DROPIN_DIR=/etc/systemd/system/prometheus-node-exporter.service.d
DROPIN="# Managed by infra/proxmox/setup_host_monitoring.sh
# 10.10.10.1 only exists once vmbr1 is up: wait for the network, and keep
# retrying (a failed bind at boot must not leave the exporter dead).
[Unit]
Wants=network-online.target
After=network-online.target
StartLimitIntervalSec=0

[Service]
Restart=always
RestartSec=5"

if ! dpkg -s prometheus-node-exporter >/dev/null 2>&1; then
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends prometheus-node-exporter >/dev/null
fi
if [[ "$(cat "$DROPIN_DIR/nexicloud.conf" 2>/dev/null)" != "$DROPIN" ]]; then
  install -d "$DROPIN_DIR"
  printf '%s\n' "$DROPIN" > "$DROPIN_DIR/nexicloud.conf"
  systemctl daemon-reload
  systemctl restart prometheus-node-exporter
fi
if [[ "$(cat "$DEFAULTS" 2>/dev/null)" != "$WANTED" ]]; then
  printf '%s\n' "$WANTED" > "$DEFAULTS"
  systemctl restart prometheus-node-exporter
fi
systemctl enable --quiet prometheus-node-exporter
ss -tlnH "( sport = :9100 )" | awk '{print "[setup_host_monitoring] listening on " $4}'
