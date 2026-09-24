#!/usr/bin/env bash
# Run an Ansible command on the controller ansible-01 from the Proxmox host.
#
# Usage: infra/proxmox/ansible.sh <ansible|ansible-playbook|ansible-lint|…> [args…]
# Example: infra/proxmox/ansible.sh ansible-playbook playbooks/site.yml
#
# Runs as "nexiadmin" in /opt/nexicloud/ansible (the read-only repo mount).
# ansible-core >= 2.19 refuses the non-blocking file handles given by
# `pct exec` and needs a UTF-8 locale: stdin is /dev/null and the output goes
# through a pipe; the exit code of the Ansible command is preserved.
set -euo pipefail

CTID=102
USER_NAME="nexiadmin"
WORKDIR="/opt/nexicloud/ansible"

(( $# >= 1 )) || { echo "usage: $0 <command> [args...]" >&2; exit 2; }
cmd=$(printf '%q ' "$@")

pct exec "$CTID" -- env -u LANG -u LANGUAGE LC_ALL=C.UTF-8 \
  su - "$USER_NAME" -c "cd $WORKDIR && export LC_ALL=C.UTF-8 ANSIBLE_FORCE_COLOR=0 && { $cmd; } </dev/null 2>&1 | cat; exit \${PIPESTATUS[0]}"
