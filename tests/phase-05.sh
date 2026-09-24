#!/usr/bin/env bash
# Phase 5: shop (LEMP + WooCommerce, MariaDB primary/replica).
# The failover test stops a front-end and always restarts it (trap).
set -euo pipefail
# shellcheck disable=SC2016 # single-quoted commands are expanded inside the CT
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

MASTER=121 SLAVE=122 WEB1=123 WEB2=124 CLIENT=100
VIP=10.10.10.110
SHOP_HOST=boutique.nexicloud.sio
WP=(/usr/local/bin/wp --path=/var/www/boutique --allow-root)
db_pw=$(cd "$REPO_ROOT/ansible" && ansible-vault view group_vars/all/vault.yml </dev/null 2>/dev/null | awk -F'"' '/vault_wp_db_password/ {print $2}')

# shellcheck disable=SC2317 # called by the EXIT trap
restore() { pct status "$WEB2" | grep -q running || pct start "$WEB2" >/dev/null 2>&1 || true; }
trap restore EXIT

shop() {  # shop PATH [curl args...]: request through the VIP with the shop Host
  local path=$1; shift
  pct exec "$CLIENT" -- curl -s --max-time 10 -H "Host: $SHOP_HOST" "$@" "http://$VIP$path"
}

section "5.1 Base de données maître/esclave"
status=$(pct exec "$SLAVE" -- mariadb -e 'SHOW REPLICA STATUS\G')
for field in Slave_IO_Running Slave_SQL_Running; do
  if grep -qE "^ *$field: Yes$" <<< "$status"; then pass "$field: Yes"; else fail "$field: $(grep -E "^ *$field:" <<< "$status" | awk '{print $2}')"; fi
done
lag=$(awk '/Seconds_Behind_Master:/ {print $2}' <<< "$status")
if [[ "$lag" =~ ^[0-9]+$ ]] && (( lag < 5 )); then pass "replication lag ${lag}s (< 5 s)"; else fail "replication lag '${lag}'"; fi
if grep -qE '^ *Using_Gtid: Slave_Pos$' <<< "$status"; then pass "replication uses GTID"; else fail "replication uses GTID"; fi
assert_cmd "binlogs enabled on the primary" bash -c "[[ \$(pct exec $MASTER -- mariadb -Nse 'SELECT @@log_bin') == 1 ]]"
assert_cmd "read_only=ON on the replica" bash -c "[[ \$(pct exec $SLAVE -- mariadb -Nse 'SELECT @@read_only') == 1 ]]"

marker="probe-$(date +%s%N)"
pct exec "$MASTER" -- mariadb wordpress -e \
  "CREATE TABLE IF NOT EXISTS nc_probe (id INT PRIMARY KEY AUTO_INCREMENT, v VARCHAR(64)); INSERT INTO nc_probe (v) VALUES ('$marker');"
seen=""
for _ in $(seq 1 10); do
  seen=$(pct exec "$SLAVE" -- mariadb wordpress -Nse "SELECT v FROM nc_probe WHERE v='$marker'" 2>/dev/null || true)
  [[ "$seen" == "$marker" ]] && break
  sleep 0.5
done
if [[ "$seen" == "$marker" ]]; then pass "row inserted on the primary is read on the replica"; else fail "row inserted on the primary not seen on the replica"; fi
# The application account (not the replication thread) cannot write on the replica.
out=$(pct exec "$WEB1" -- mariadb -h 10.10.10.$SLAVE -u wordpress -p"$db_pw" wordpress \
  -e "INSERT INTO nc_probe (v) VALUES ('must-fail')" 2>&1 || true)
if grep -q 'ERROR 1290' <<< "$out"; then pass "write on the replica refused (ERROR 1290 read-only)"; else fail "write on the replica: $out"; fi
pct exec "$MASTER" -- mariadb wordpress -e 'DROP TABLE nc_probe'

section "5.2 Frontaux web WordPress + WooCommerce"
for ct in "$WEB1" "$WEB2"; do
  assert_cmd "CT $ct: wp core is-installed returns 0" pct exec "$ct" -- "${WP[@]}" core is-installed
  assert_cmd "CT $ct: WooCommerce active" pct exec "$ct" -- "${WP[@]}" plugin is-active woocommerce
done
code=$(shop / -o /dev/null -w '%{http_code}')
if [[ "$code" == 200 ]]; then pass "boutique answers 200 through the VIP"; else fail "boutique through the VIP: $code"; fi
assert_http "boutique answers 200 through the host port 80" "http://192.168.1.222/" 200 -H "Host: $SHOP_HOST"
products=$(pct exec "$WEB1" -- "${WP[@]}" post list --post_type=product --post_status=publish --format=count)
if (( products > 0 )); then pass "$products demo products published"; else fail "no product published"; fi
# Slug and title of the same product (two list queries may not return the
# same product when dates are equal).
pid=$(pct exec "$WEB1" -- "${WP[@]}" post list --post_type=product --post_status=publish --field=ID --orderby=ID --order=ASC --posts_per_page=1)
slug=$(pct exec "$WEB1" -- "${WP[@]}" post get "$pid" --field=post_name)
title=$(pct exec "$WEB1" -- "${WP[@]}" post get "$pid" --field=post_title)
# Captured first: with pipefail, "curl | grep -q" fails on SIGPIPE when grep
# stops early, even though the text was found.
page=$(shop "/product/$slug/")
if grep -qF "<title>$title" <<< "$page"; then pass "product page /product/$slug/ shows \"$title\""; else fail "product page /product/$slug/ does not show \"$title\""; fi

backends=$(for _ in $(seq 1 10); do shop / -o /dev/null -D - | tr -d '\r' | awk 'tolower($1)=="x-backend:" {print $2}'; done | sort -u | tr '\n' ' ')
if [[ "$backends" == "shop-web-01 shop-web-02 " ]]; then pass "requests without cookie spread over both front-ends"; else fail "front-ends seen: $backends"; fi
sticky=$(for _ in $(seq 1 6); do shop / -o /dev/null -D - -b SERVERID=shop-web-02 | tr -d '\r' | awk 'tolower($1)=="x-backend:" {print $2}'; done | sort -u | tr '\n' ' ')
if [[ "$sticky" == "shop-web-02 " ]]; then pass "sticky sessions: cookie SERVERID keeps the same front-end"; else fail "sticky sessions: $sticky"; fi

# Shared uploads: a file written by one front-end is served by the other.
probe="nc-probe-$(date +%s).txt"
pct exec "$WEB1" -- su -s /bin/sh www-data -c "echo shared > /var/www/boutique/wp-content/uploads/$probe"
got=$(pct exec "$CLIENT" -- curl -s --max-time 5 -H "Host: $SHOP_HOST" "http://10.10.10.$WEB2/wp-content/uploads/$probe")
pct exec "$WEB1" -- rm -f "/var/www/boutique/wp-content/uploads/$probe"
if [[ "$got" == shared ]]; then pass "uploads shared between the front-ends"; else fail "uploads not shared ('$got')"; fi
code=$(pct exec "$CLIENT" -- curl -s -o /dev/null -w '%{http_code}' -H "Host: $SHOP_HOST" "http://10.10.10.$WEB1/wp-content/uploads/x.php")
if [[ "$code" == 403 ]]; then pass "PHP execution denied in uploads (403)"; else fail "PHP in uploads: $code"; fi

# Front-end failure: the shop keeps answering.
pct stop "$WEB2"
codes=$(for _ in $(seq 1 20); do shop / -o /dev/null -w '%{http_code}\n'; sleep 0.2; done)
pct start "$WEB2"
n200=$(grep -c '^200$' <<< "$codes" || true)
if (( n200 == 20 )); then pass "shop-web-02 stopped: 20/20 HTTP 200"; else fail "shop-web-02 stopped: $n200/20 ($(sort <<< "$codes" | uniq -c | tr -s ' \n' ' '))"; fi
# A client pinned to the stopped front-end is moved to the other one.
code=$(shop / -o /dev/null -w '%{http_code}' -b SERVERID=shop-web-02 || true)
if [[ "$code" == 200 ]]; then pass "client pinned to a restarted/stopped front-end still served"; else fail "pinned client: $code"; fi

summary
