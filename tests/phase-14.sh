#!/usr/bin/env bash
# Phase 14: stress bench with Docker workers autoscaled from Prometheus.
# 14.2 runs a short load test, then puts the bench back in its initial state
# (load stopped, back to the minimum replicas): replayable.
set -euo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

CT=142 CLIENT=100 VIP=10.10.10.110
URL=https://stress.nexicloud.sio
PROM=http://10.10.10.141:9090/api/v1
VAULT="$REPO_ROOT/ansible/group_vars/all/vault.yml"
VAULT_PASS=/root/.config/nexicloud/vault_pass

pw=$(ansible-vault view --vault-password-file "$VAULT_PASS" "$VAULT" | awk '/^vault_stress_console_password:/ {print $2}')
# api <method> <path> [json]: the console API from test-01, through HAProxy (TLS verified).
api() {
  local args=(-s --max-time 15 -u "admin:$pw" -X "$1")
  [[ -n "${3:-}" ]] && args+=(-H 'Content-Type: application/json' -d "$3")
  pct exec "$CLIENT" -- curl "${args[@]}" "$URL$2"
}
promq() { curl -s --max-time 10 --data-urlencode "query=$1" "$PROM/query" | jq -r '.data.result[0].value[1] // "none"'; }
workers() { pct exec "$CT" -- docker ps -q --filter label=nexicloud.stress=worker --filter status=running | wc -l; }

section "14.1 Plateforme du banc"
assert_cmd "CT $CT (stress-01) running" bash -c "pct status $CT | grep -q running"
states=$(pct exec "$CT" -- /opt/stress/stress.sh compose ps --format '{{.Service}}={{.Health}}' 2>/dev/null | sort | tr '\n' ' ')
if [[ "$states" == "console=healthy traefik=healthy " ]]; then pass "stack healthy: $states"; else fail "stack: '$states'"; fi
assert_cmd "Traefik image pinned by digest" pct exec "$CT" -- grep -q 'image: traefik:.*@sha256:' /opt/stress/compose.yaml
h=$(pct exec "$CLIENT" -- curl -s --max-time 10 "$URL/healthz" || true)
if jq -e '.status == "ok" and .prometheus == true' <<< "$h" >/dev/null 2>&1; then pass "$URL/healthz ok, Prometheus reachable (from test-01, TLS verified)"; else fail "healthz: ${h:0:120}"; fi
code=$(pct exec "$CLIENT" -- curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$URL/")
if [[ "$code" == 401 ]]; then pass "page without password: 401"; else fail "page without password: $code"; fi
code=$(pct exec "$CLIENT" -- curl -s -o /dev/null -w '%{http_code}' --max-time 10 -u "admin:$pw" "$URL/")
if [[ "$code" == 200 ]]; then pass "page with the password: 200"; else fail "page with the password: $code"; fi
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 --resolve "stress.nexicloud.sio:443:192.168.1.222" "$URL/healthz")
if [[ "$code" == 200 ]]; then pass "through the host port 443 (home LAN path): 200"; else fail "through the host: $code"; fi
ts_ip=$(ip -4 -br addr show tailscale0 2>/dev/null | awk '{print $3}' | cut -d/ -f1 || true)
if [[ -n "$ts_ip" ]]; then
  code=$(curl -s -o /dev/null -w '%{http_code}' --interface "$ts_ip" --resolve "stress.nexicloud.sio:443:$VIP" "$URL/healthz")
  if [[ "$code" == 403 ]]; then pass "refused from other networks (Tailscale: 403)"; else fail "from Tailscale: $code"; fi
fi
code=$(pct exec "$CLIENT" -- curl -s -o /dev/null -w '%{http_code}' --max-time 10 -u "admin:$pw" -X POST -d 'profile=palier' "$URL/api/load")
if [[ "$code" == 415 ]]; then pass "form POST refused (CSRF guard): 415"; else fail "form POST: $code"; fi
for port in 8000 8082; do
  if pct exec "$CLIENT" -- timeout 3 bash -c "</dev/tcp/10.10.10.$CT/$port" 2>/dev/null; then fail "port $port reachable from test-01"; else pass "port $port filtered for test-01"; fi
done
assert_cmd "console port reachable from corp-lb-01" pct exec 115 -- timeout 3 bash -c "</dev/tcp/10.10.10.$CT/8000"
up=$(promq "up{job=\"traefik_stress\"}")
if [[ "$up" == 1 ]]; then pass "Prometheus scrapes Traefik (job traefik_stress up)"; else fail "job traefik_stress: $up"; fi
probe=$(promq "probe_success{instance=\"$URL/healthz\"}")
if [[ "$probe" == 1 ]]; then pass "blackbox probe of the console UP"; else fail "blackbox probe: $probe"; fi
assert_cmd "stress-01 in the vzdump job of the standard CTs" bash -c \
  "pvesh get /cluster/backup/nexicloud-standard --output-format json | jq -e '.vmid | split(\",\") | index(\"$CT\")'"

section "14.2 Autoscaling piloté par Prometheus"
# Known starting point: automatic mode, 1 to 6 replicas, 10 req/s each, 20 s cooldown.
api POST /api/load/stop '{}' >/dev/null
api POST /api/scaler '{"mode":"auto","min":1,"max":6,"target_rps":10,"cooldown":20}' >/dev/null
for _ in $(seq 60); do [[ $(workers) -eq 1 ]] && break; sleep 2; done
n0=$(workers)
if [[ "$n0" -eq 1 ]]; then pass "at rest: 1 worker (the minimum)"; else fail "at rest: $n0 workers"; fi
api POST /api/load '{"profile":"palier","rps":45,"duration":90,"work_ms":10}' >/dev/null
max=0 rps=none
for _ in $(seq 40); do
  sleep 2
  n=$(workers); (( n > max )) && max=$n
  (( max >= 4 )) && { rps=$(promq "sum(rate(traefik_service_requests_total{service=\"workers@docker\"}[20s]))"); break; }
done
if (( max >= 4 )); then pass "under load (45 req/s): scaled up to $max workers (Prometheus: ${rps%.*} req/s)"; else fail "under load: only $max workers"; fi
st=$(api GET /api/state)
ready=$(jq '[.containers[] | select(.state == "pret")] | length' <<< "$st")
ok=$(jq -r '.load.totals.ok // 0' <<< "$st")
if (( ready >= 2 && ok > 0 )); then pass "requests served by $ready ready workers ($ok OK)"; else fail "ready=$ready ok=$ok"; fi
api POST /api/load/stop '{}' >/dev/null
for _ in $(seq 60); do [[ $(workers) -eq 1 ]] && break; sleep 3; done
n1=$(workers)
if [[ "$n1" -eq 1 ]]; then pass "after the load: back to 1 worker (drained then removed)"; else fail "after the load: $n1 workers"; fi
left=$(pct exec "$CT" -- docker ps -aq --filter label=nexicloud.stress=worker --filter status=exited | wc -l)
if [[ "$left" -eq 0 ]]; then pass "no stopped worker left behind (AutoRemove)"; else fail "$left stopped workers left"; fi
ev=$(api GET /api/state | jq '[.events[] | select(.kind == "scale_up" or .kind == "scale_down")] | length')
if (( ev >= 2 )); then pass "scale up and scale down events logged ($ev)"; else fail "scale events: $ev"; fi

# Overload beyond the capacity (2 workers x 0.5 CPU at 20 ms = ~40 req/s, 200
# sent): errors are expected, but the bench must recover by itself (regression
# of 2026-11-30: no Traefik timeout, thousands of CLOSE-WAIT sockets, Traefik
# stuck at 150 % CPU after the test).
api POST /api/scaler '{"mode":"manuel","replicas":2}' >/dev/null
api POST /api/load '{"profile":"palier","rps":200,"duration":20,"work_ms":20}' >/dev/null
sleep 35
tpid=$(pct exec "$CT" -- docker inspect -f '{{.State.Pid}}' stress-traefik-1)
cw=$(pct exec "$CT" -- nsenter -t "$tpid" -n ss -tanH state close-wait | wc -l)
th=$(pct exec "$CT" -- docker inspect -f '{{.State.Health.Status}}' stress-traefik-1)
if (( cw < 20 )) && [[ "$th" == healthy ]]; then pass "after an overload (200 req/s for ~40 req/s of capacity): Traefik healthy, $cw CLOSE-WAIT socket(s)"; else fail "after an overload: Traefik $th, $cw CLOSE-WAIT sockets"; fi
api POST /api/scaler '{"mode":"auto","min":1,"max":6,"target_rps":10,"cooldown":20}' >/dev/null
for _ in $(seq 40); do [[ $(workers) -eq 1 ]] && break; sleep 3; done

section "14.3 Page temps réel"
sse=$(pct exec "$CLIENT" -- curl -s -N --max-time 3 -u "admin:$pw" "$URL/api/stream" || true)
line=$(grep -m1 '^data: ' <<< "$sse" | cut -c7-)
if jq -e 'has("containers") and has("prom") and has("events") and has("scaler") and has("load")' <<< "$line" >/dev/null 2>&1; then
  pass "SSE stream through HAProxy: full state every second"
else
  fail "SSE stream: ${line:0:120}"
fi
assert_file_nonempty "runbook docs/runbooks/banc-de-stress.md" "$REPO_ROOT/docs/runbooks/banc-de-stress.md"

summary
