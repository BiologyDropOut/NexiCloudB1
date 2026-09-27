#!/usr/bin/env bash
# Internal certificate authority of the PoC (task 10.1). Idempotent.
#
# .sio is a fictitious TLD: no public CA (Let's Encrypt) can issue for it.
# A small offline CA is enough: HAProxy is the only TLS endpoint and its
# certificate is issued by Ansible (roles/haproxy/tasks/tls.yml), so a CA
# server (step-ca) would only cost RAM.
#  - the CA key goes into the Ansible vault (vault_pki_ca_key), never in clear;
#  - the CA certificate (public) goes into ansible/pki/nexicloud-ca.pem;
#  - name constraints: even if the key leaked, it could only sign names of
#    nexicloud.sio and the PoC addresses, not e.g. a bank's site;
#  - the certificate is also trusted by the host (the tests run from it).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CA_CERT="$REPO_ROOT/ansible/pki/nexicloud-ca.pem"
VAULT="$REPO_ROOT/ansible/group_vars/all/vault.yml"
VAULT_PASS=/root/.config/nexicloud/vault_pass
TRUST=/usr/local/share/ca-certificates/nexicloud-ca.crt

log() { printf '[create_ca] %s\n' "$*"; }
die() { printf '[create_ca] ERROR: %s\n' "$*" >&2; exit 1; }

# ansible-vault refuses non-blocking file handles (e.g. under `pct exec` or an
# agent): stdin and stderr are redirected, stdout is always a file or a pipe.
vault_view() {
  ansible-vault view --vault-password-file "$VAULT_PASS" "$VAULT" </dev/null 2>/tmp/create_ca.err ||
    die "cannot read the vault: $(cat /tmp/create_ca.err)"
}

vault_clear=$(vault_view)
has_key=0
grep -q '^vault_pki_ca_key:' <<< "$vault_clear" && has_key=1
if [[ -s "$CA_CERT" && $has_key == 1 ]]; then
  log "CA already exists: $(openssl x509 -in "$CA_CERT" -noout -subject -enddate | tr '\n' ' ')"
elif [[ -s "$CA_CERT" || $has_key == 1 ]]; then
  die "half-created CA (certificate or key missing): fix by hand, do not overwrite"
else
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  chmod 700 "$work"
  openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-384 -out "$work/ca.key"
  openssl req -x509 -new -key "$work/ca.key" -sha384 -days 3650 -out "$work/ca.pem" \
    -subj "/O=NexiCloud (PoC ArchiSIO)/CN=NexiCloud Internal Root CA" \
    -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -addext "subjectKeyIdentifier=hash" \
    -addext "nameConstraints=critical,permitted;DNS:nexicloud.sio,permitted;DNS:.nexicloud.sio,permitted;IP:10.10.10.0/255.255.255.0,permitted;IP:192.168.1.222/255.255.255.255"
  # Append the key to the vault (decrypted only in the temporary directory).
  printf '%s\n' "$vault_clear" > "$work/vault.yml"
  { echo "vault_pki_ca_key: |"; sed 's/^/  /' "$work/ca.key"; } >> "$work/vault.yml"
  ansible-vault encrypt --vault-password-file "$VAULT_PASS" --output "$work/vault.enc" "$work/vault.yml" \
    </dev/null >/dev/null 2>/tmp/create_ca.err || die "vault encryption failed: $(cat /tmp/create_ca.err)"
  # Encrypted, so readable by the controller's user (ansible-vault writes 0600).
  install -m 0644 "$work/vault.enc" "$VAULT"
  install -D -m 0644 "$work/ca.pem" "$CA_CERT"
  log "CA created: $CA_CERT, key added to the vault"
fi

if ! cmp -s "$CA_CERT" "$TRUST"; then
  install -m 0644 "$CA_CERT" "$TRUST"
  update-ca-certificates >/dev/null
  log "CA trusted by the host"
fi
