#!/usr/bin/env bash
# Phase 8: monitoring.
# The alert test stops corp-web-01 and always restarts it (trap).
set -euo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

MON=10.10.10.141 VIP=10.10.10.110 WEB=111
PROM="http://$MON:9090/api/v1"
AM="http://$MON:9093/api/v2"
DASH="$REPO_ROOT/ansible/roles/grafana/files/dashboards/nexicloud-overview.json"
grafana_pw=$(cd "$REPO_ROOT/ansible" && ansible-vault view group_vars/all/vault.yml </dev/null 2>/dev/null | awk -F'"' '/vault_grafana_admin_password/ {print $2}')

# shellcheck disable=SC2317 # called by the EXIT trap
restore() { pct status "$WEB" | grep -q running || pct start "$WEB" >/dev/null 2>&1 || true; }
trap restore EXIT

promq() { curl -s --max-time 10 --data-urlencode "query=$1" "$PROM/query"; }
# HTTPS through HAProxy on the VIP (the host trusts the internal CA, task 10.1).
TO_VIP=(--resolve "monitor.nexicloud.sio:443:$VIP")
grafana() { curl -s --max-time 10 -u "admin:$grafana_pw" "${TO_VIP[@]}" "$@"; }

section "8.1 Stack de supervision"
for svc in prometheus prometheus-alertmanager prometheus-blackbox-exporter grafana-server; do
  assert_cmd "monitor-01: $svc active" pct exec 141 -- systemctl is-active --quiet "$svc"
done

# Every CT of the inventory, plus the Proxmox host, is scraped and UP.
inventory=$("$REPO_ROOT/infra/proxmox/ansible.sh" ansible-inventory --list 2>/dev/null | jq -r '._meta.hostvars | keys[]' | sort)
node_up=$(promq 'up{job="node"} == 1' | jq -r '.data.result[].metric.instance' | sort)
missing=$(comm -23 <(printf '%s\npve\n' "$inventory" | sort) <(echo "$node_up"))
if [[ -z "$missing" ]]; then pass "node_exporter UP on all $(wc -l <<< "$inventory") CTs + the host"; else fail "node_exporter not UP: $(tr '\n' ' ' <<< "$missing")"; fi
for job in haproxy mysqld blackbox_http; do
  counts=$(promq "count(up{job=\"$job\"}) - count(up{job=\"$job\"} == 1) or count(up{job=\"$job\"})" | jq -r '.data.result[0].value[1] // "none"')
  total=$(promq "count(up{job=\"$job\"})" | jq -r '.data.result[0].value[1] // 0')
  if [[ "$counts" == 0 && "$total" -gt 0 ]]; then pass "job $job: $total/$total targets UP"; else fail "job $job: $counts targets DOWN (of $total)"; fi
done
lag=$(promq 'mysql_slave_status_seconds_behind_master' | jq -r '.data.result[0].value[1] // "none"')
if [[ "$lag" =~ ^[0-9]+$ ]]; then pass "replication lag collected (${lag}s)"; else fail "replication lag metric missing"; fi
up_backends=$(promq 'count(haproxy_server_status{state="UP"} == 1)' | jq -r '.data.result[0].value[1] // 0')
if (( up_backends > 0 )); then pass "HAProxy exporter: $up_backends servers UP"; else fail "HAProxy exporter: no server status"; fi
ram=$(promq 'node_memory_MemAvailable_bytes{instance="pve"} / node_memory_MemTotal_bytes{instance="pve"}' | jq -r '.data.result[0].value[1] // "none"')
if awk -v r="$ram" 'BEGIN {exit !(r > 0.15)}'; then pass "node free RAM $(awk -v r="$ram" 'BEGIN {printf "%.0f", r*100}') % (> 15 %, CLAUDE.md), NodeMemoryLow rule loaded"; else fail "node free RAM: $ram"; fi
assert_cmd "rule NodeMemoryLow loaded" bash -c "curl -s '$PROM/rules' | jq -e '.data.groups[].rules[] | select(.name == \"NodeMemoryLow\")' >/dev/null"
assert_cmd "host exporter only on the internal bridge (10.10.10.1:9100)" bash -c "[[ \$(ss -tlnH '( sport = :9100 )' | awk '{print \$4}') == 10.10.10.1:9100 ]]"

# Grafana: restricted access, provisioned dashboard identical to the repo.
code=$(pct exec 100 -- curl -s -o /dev/null -w '%{http_code}' --max-time 10 https://monitor.nexicloud.sio/api/health)
if [[ "$code" == 200 ]]; then pass "Grafana on https://monitor.nexicloud.sio (from test-01)"; else fail "Grafana from test-01: $code"; fi
ts_ip=$(ip -4 -br addr show tailscale0 2>/dev/null | awk '{print $3}' | cut -d/ -f1 || true)
if [[ -n "$ts_ip" ]]; then
  code=$(curl -s -o /dev/null -w '%{http_code}' --interface "$ts_ip" "${TO_VIP[@]}" https://monitor.nexicloud.sio/login)
  if [[ "$code" == 403 ]]; then pass "Grafana refused from other networks (Tailscale: 403)"; else fail "Grafana from Tailscale: $code"; fi
fi
assert_cmd "14633 not exposed (Grafana goes through ports 80/443)" bash -c "! nft list chain ip portfw portfw | grep -q 'dport 14633 '"
live=$(grafana https://monitor.nexicloud.sio/api/dashboards/uid/nexicloud-overview)
# Content comparison: the version number is Grafana's own counter (it starts
# again at 1 on a new Grafana database, see task 12.1).
content='[.panels[] | {title, exprs: [.targets[]?.expr]}]'
if [[ $(jq -r '.meta.provisioned' <<< "$live") == true && \
      $(jq -c ".dashboard | $content" <<< "$live") == "$(jq -c "$content" "$DASH")" ]]; then
  pass "dashboard \"$(jq -r .title "$DASH")\" provisioned from the repo JSON ($(jq '.panels | length' "$DASH") panels, same queries)"
else
  fail "dashboard not in sync with the repo JSON"
fi
empty=""
while IFS= read -r expr; do
  [[ $(promq "$expr" | jq -r '.data.result | length') -gt 0 ]] || empty+=" [$expr]"
done < <(jq -r '.panels[].targets[].expr' "$DASH")
if [[ -z "$empty" ]]; then pass "every dashboard panel returns data"; else fail "empty panels:$empty"; fi

# Alert: corp-web-01 stopped -> InstanceDown in Alertmanager in less than 2 min.
pct stop "$WEB"
start=$(date +%s)
fired=""
while (( $(date +%s) - start < 120 )); do
  n=$(curl -s --max-time 5 "$AM/alerts?active=true&filter=alertname%3D%22InstanceDown%22&filter=instance%3D%22corp-web-01%22" | jq length)
  if (( n > 0 )); then fired=$(( $(date +%s) - start )); break; fi
  sleep 3
done
pct start "$WEB"
if [[ -n "$fired" ]]; then pass "corp-web-01 stopped: InstanceDown in Alertmanager after ${fired}s (< 2 min)"; else fail "no InstanceDown alert within 2 min"; fi
# Back to normal: the target is UP again (the alert then resolves).
back=""
for _ in $(seq 1 30); do
  [[ $(promq 'up{instance="corp-web-01"}' | jq -r '.data.result[0].value[1] // 0') == 1 ]] && { back=1; break; }
  sleep 3
done
if [[ -n "$back" ]]; then pass "corp-web-01 restarted and UP again in Prometheus"; else fail "corp-web-01 not UP again"; fi

summary
