#!/usr/bin/env bash
# Load test of the Corporate site (task 10.3), run by hand, not by run_all.sh.
#
# Progressive siege (50, 100, 200 users, 60 s each) from test-01 on the VIP,
# before the scale-out (3 backends: corp-web-04 in maintenance) and after it
# (4 backends). Writes docs/test-reports/charge/results.csv, then charts.py
# draws the SVG charts of docs/test-reports/charge.md.
#
# Nothing is changed in the configuration: test-01 is exempted at runtime
# (HAProxy ACL + fail2ban ignoreip) and corp-web-04 is put in maintenance
# through the HAProxy runtime API. Everything is reverted on exit (trap).
# shellcheck disable=SC2016 # single-quoted awk programs run inside the CT
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$REPO_ROOT/docs/test-reports/charge"
CLIENT=100 CLIENT_IP=10.10.10.100 LBS=(115 116)
URL=https://www.nexicloud.sio/
read -r -a LEVELS <<< "${LEVELS:-50 100 200}"
DURATION=${DURATION:-60S}
PAUSE=${PAUSE:-20}
# test-01 has 1 vCPU: siege saturates it long before the infrastructure (first
# run, results-client-1vcpu.csv). It gets more vCPU for the test, then its
# configuration is restored.
CLIENT_CORES=${CLIENT_CORES:-4}
RESULTS=${RESULTS:-results.csv}
CTS=(100 111 112 113 114 115 116)   # CPU measured for the client, the backends and the LBs

log() { printf '[charge] %s\n' "$*" >&2; }
hap() { pct exec "$1" -- bash -c "echo '$2' | socat stdio /run/haproxy/admin.sock"; }
cpu_usec() { awk '/^usage_usec/ {print $2}' "/sys/fs/cgroup/lxc/$1/cpu.stat"; }
# Requests sent to each Corporate backend so far (both LBs): "<server> <count>".
backend_hits() {
  for lb in "${LBS[@]}"; do hap "$lb" "show stat"; done |
    awk -F, '$1 == "be_corp_web" && $2 ~ /^corp-web/ {s[$2] += $8} END {for (k in s) print k, s[k]}' | sort
}

orig_cores=$(pct config "$CLIENT" | awk '/^cores:/ {print $2}')
restore() {
  pct set "$CLIENT" --cores "${orig_cores:-1}" || true
  for lb in "${LBS[@]}"; do
    hap "$lb" "del acl /etc/haproxy/trusted_src.acl $CLIENT_IP" >/dev/null 2>&1 || true
    pct exec "$lb" -- fail2ban-client set haproxy-ratelimit delignoreip "$CLIENT_IP" >/dev/null 2>&1 || true
    hap "$lb" "set server be_corp_web/corp-web-04 state ready" >/dev/null 2>&1 || true
  done
  log "restored: $CLIENT_IP limited again, corp-web-04 ready, test-01 back to ${orig_cores:-1} vCPU"
}
trap restore EXIT

for lb in "${LBS[@]}"; do
  hap "$lb" "add acl /etc/haproxy/trusted_src.acl $CLIENT_IP" >/dev/null
  pct exec "$lb" -- fail2ban-client set haproxy-ratelimit addignoreip "$CLIENT_IP" >/dev/null
  pct exec "$lb" -- fail2ban-client set haproxy-ratelimit unbanip "$CLIENT_IP" >/dev/null 2>&1 || true
done
log "test-01 exempted from the rate limit and from fail2ban (runtime only)"
pct set "$CLIENT" --cores "$CLIENT_CORES"
log "test-01: $CLIENT_CORES vCPU during the test"

mkdir -p "$OUT"
csv="$OUT/$RESULTS"
echo "scenario,backends,users,duration_s,transactions,rps,ok,errors,error_pct,p50_ms,p95_ms,p99_ms,max_ms,client_cpu,backends_cpu,lbs_cpu,host_mem_avail_pct,distribution" > "$csv"

for scenario in avant apres; do
  if [[ $scenario == avant ]]; then state=maint; backends=3; else state=ready; backends=4; fi
  for lb in "${LBS[@]}"; do hap "$lb" "set server be_corp_web/corp-web-04 state $state" >/dev/null; done
  for users in "${LEVELS[@]}"; do
    log "$scenario: $backends backends, $users users, $DURATION"
    sleep "$PAUSE"
    declare -A before=()
    for ct in "${CTS[@]}"; do before[$ct]=$(cpu_usec "$ct"); done
    hits_before=$(backend_hits)
    start=$(date +%s.%N)
    # -v: one line per hit ("HTTP/1.1 200 0.02 secs: 1374 bytes ==> GET /").
    # The siege parser also fetches the page resources (style.css), like a browser.
    pct exec "$CLIENT" -- bash -c "siege -c $users -t $DURATION -b -v '$URL' > /root/siege.log 2>&1 || true"
    elapsed=$(echo "$(date +%s.%N) - $start" | bc)
    declare -A used=()
    for ct in "${CTS[@]}"; do used[$ct]=$(( $(cpu_usec "$ct") - before[$ct] )); done
    mem=$(awk '/MemTotal/ {t=$2} /MemAvailable/ {a=$2} END {printf "%.0f", a * 100 / t}' /proc/meminfo)
    # Response times (s -> ms) and codes, from the verbose lines.
    # (siege colours its output: ANSI codes removed; times have a 10 ms resolution)
    stats=$(pct exec "$CLIENT" -- sed 's/\x1b\[[0-9;]*m//g' /root/siege.log | awk '/^HTTP\/[0-9.]+ [0-9]+ / {print $2, $3 * 1000}' | sort -k2 -n | awk '
      {n++; t[n] = $2; if ($1 ~ /^[23]/) ok++}
      END {
        if (n == 0) {print "0 0 0 0 0 0 0"; exit}
        printf "%d %d %d %.0f %.0f %.0f %.0f\n", n, ok, n - ok, t[int(n * 0.50 + 0.5)], t[int(n * 0.95 + 0.5)], t[int(n * 0.99 + 0.5)], t[n]
      }')
    read -r n ok bad p50 p95 p99 max <<< "$stats"
    # siege's own failures (timeouts, resets) are not HTTP lines: taken from its summary.
    failed=$(pct exec "$CLIENT" -- awk -F: '/Failed transactions/ {gsub(/ /, "", $2); print $2}' /root/siege.log)
    bad=$(( bad + ${failed:-0} ))
    total=$(( ok + bad ))
    rps=$(echo "scale=1; $n / ${DURATION%S}" | bc)
    if (( total > 0 )); then err=$(echo "scale=2; 100 * $bad / $total" | bc); else err=0; fi
    # Requests received by each backend during the run (HAProxy counters).
    dist=$(join <(echo "$hits_before") <(backend_hits) | awk '{printf "%s=%d ", $1, $3 - $2}')
    cpu() { local sum=0 ct; for ct in "$@"; do sum=$(( sum + used[$ct] )); done; echo "scale=2; $sum / 1000000 / $elapsed" | bc; }
    echo "$scenario,$backends,$users,${DURATION%S},$n,$rps,$ok,$bad,$err,$p50,$p95,$p99,$max,$(cpu 100),$(cpu 111 112 113 114),$(cpu 115 116),$mem,$dist" >> "$csv"
    log "  $n hits, $rps req/s, p95 ${p95} ms, errors ${err} %, host RAM available ${mem} %"
    if (( mem < 15 )); then log "host free RAM under 15 % (CLAUDE.md): stopping"; exit 1; fi
    unset before used
  done
done
python3 "$REPO_ROOT/tests/load/charts.py" "$csv" "$OUT"
log "results: $csv"
