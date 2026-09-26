#!/usr/bin/env bash
# Phase 3: Ansible.
# shellcheck disable=SC2016 # single-quoted commands are expanded inside the CT (pct exec)
set -euo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

ANSIBLE="$REPO_ROOT/infra/proxmox/ansible.sh"
ADMIN=nexiadmin
# CTs managed over SSH (ansible-01 manages itself with a local connection).
MANAGED=(100 101)

section "3.1 Contrôleur Ansible"
assert_cmd "CT 102 (ansible-01) is running" bash -c "pct status 102 | grep -q running"
assert_cmd "repo mounted read-only on ansible-01" \
  pct exec 102 -- bash -c 'findmnt -no OPTIONS /opt/nexicloud | grep -qw ro'
# Pattern built at runtime so that this file does not match itself.
pk_marker="BEGIN OPENSSH"; pk_marker+=" PRIVATE KEY"
if git -C "$REPO_ROOT" grep -qF "$pk_marker"; then
  fail "a private key is committed in the repo"
else
  pass "ansible-01 private key never leaves the CT (not in the repo)"
fi
inv=$("$ANSIBLE" ansible-inventory --list 2>/dev/null || true)
# --graph lists empty groups too (--list omits them).
graph=$("$ANSIBLE" ansible-inventory --graph 2>/dev/null || true)
for group in dns corp_web corp_lb shop_web shop_db dev monitoring; do
  if grep -q -- "--@$group:" <<< "$graph"; then
    pass "inventory group $group exists"
  else
    fail "inventory group $group exists"
  fi
done

section "3.2 Rôle common"
ping_out=$("$ANSIBLE" ansible all -m ansible.builtin.ping 2>&1 || true)
n_hosts=$(jq -r '._meta.hostvars | length' <<< "$inv" 2>/dev/null || echo 0)
n_ok=$(grep -c 'SUCCESS' <<< "$ping_out" || true)
if (( n_hosts > 0 && n_ok == n_hosts )); then pass "ansible all -m ping: $n_ok/$n_hosts SUCCESS"; else fail "ansible all -m ping: $n_ok/$n_hosts SUCCESS"; fi

# Idempotence (CLAUDE.md): the SECOND run of site.yml changes nothing. A first
# run converges (it may legitimately apply security updates published since
# the last run, e.g. a PHP point release), then the second must be changed=0.
"$ANSIBLE" ansible-playbook playbooks/site.yml >/dev/null 2>&1 || true
recap=$("$ANSIBLE" ansible-playbook playbooks/site.yml 2>&1 | grep -E ': ok=[0-9]+' || true)
if [[ -n "$recap" ]] && ! grep -qvE 'changed=0 +unreachable=0 +failed=0' <<< "$recap"; then
  pass "site.yml idempotent: 2nd run changed=0 on $(wc -l <<< "$recap") hosts"
else
  fail "site.yml is idempotent: $(tr -s ' ' <<< "$recap" | tr '\n' ';')"
fi
assert_cmd "ansible-lint passes" "$ANSIBLE" ansible-lint

for ct in "${MANAGED[@]}"; do
  ip="10.10.10.$ct"
  ssh_opts=(-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)
  assert_cmd "CT $ct: $ADMIN logs in with a key and has sudo" ssh "${ssh_opts[@]}" "$ADMIN@$ip" sudo -n true
  assert_cmd "CT $ct: root SSH login refused" bash -c "! ssh ${ssh_opts[*]} root@$ip true"
  sshd=$(pct exec "$ct" -- sshd -T 2>/dev/null)
  for kv in "permitrootlogin no" "passwordauthentication no" "kbdinteractiveauthentication no"; do
    if grep -qx "$kv" <<< "$sshd"; then pass "CT $ct: sshd $kv"; else fail "CT $ct: sshd $kv"; fi
  done
  assert_cmd "CT $ct: unattended-upgrades enabled" \
    pct exec "$ct" -- bash -c 'apt-config dump | grep -q "APT::Periodic::Unattended-Upgrade \"1\"" && systemctl is-enabled --quiet unattended-upgrades'
  assert_cmd "CT $ct: timezone Europe/Paris" pct exec "$ct" -- bash -c '[[ $(readlink /etc/localtime) == */Europe/Paris ]]'
  assert_cmd "CT $ct: /tmp tmpfs masked (RAM budget)" pct exec "$ct" -- bash -c '[[ $(systemctl is-enabled tmp.mount 2>&1) == masked ]]'
done
assert_cmd "test-01 resolver is dns-01" pct exec 100 -- grep -qx 'nameserver 10.10.10.101' /etc/resolv.conf
assert_cmd "test-01 resolves www.nexicloud.sio through its resolver" \
  pct exec 100 -- bash -c '[[ $(getent hosts www.nexicloud.sio | cut -d" " -f1) == 10.10.10.110 ]]'
assert_cmd "dns-01 resolver is its own Unbound" pct exec 101 -- grep -qx 'nameserver 127.0.0.1' /etc/resolv.conf
# NTP: CTs share the host clock, synchronised by chrony.
offset=$(chronyc tracking | awk '/^System time/ {print $4}')
if awk -v o="$offset" 'BEGIN { exit !(o < 1) }'; then pass "host clock synchronised (offset ${offset}s)"; else fail "host clock offset ${offset}s"; fi
assert_cmd "chrony steps large offsets (makestep 1 -1)" grep -qx 'makestep 1 -1' /etc/chrony/conf.d/nexicloud.conf

section "3.3 Reprise du DNS en Ansible"
assert_cmd "dns-01 Unbound config is deployed by Ansible" \
  pct exec 101 -- grep -q 'role unbound' /etc/unbound/unbound.conf.d/nexicloud.conf
assert_cmd "no DNS provisioning outside Ansible remains" test ! -e "$REPO_ROOT/infra/proxmox/provision_dns.sh"
assert_cmd "tests/phase-02.sh still passes" "$REPO_ROOT/tests/phase-02.sh"

summary
