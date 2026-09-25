#!/usr/bin/env bash
# Install the management toolchain on the Proxmox host (task 0.3).
# Idempotent: apt skips packages that are already installed.
set -euo pipefail

PACKAGES=(git gh ansible ansible-lint yamllint shellcheck jq pre-commit gitleaks)

apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "${PACKAGES[@]}"

# hadolint (Dockerfile lint) is not packaged in Debian: pinned release, checksum verified.
HADOLINT_VERSION=2.15.1
HADOLINT_SHA256=c7187db94eeeeca956519a6af171adc31453941a1e777961f6e680f697c8c507
if ! hadolint --version 2>/dev/null | grep -q "$HADOLINT_VERSION"; then
  tmp=$(mktemp)
  curl -fsSL -o "$tmp" "https://github.com/hadolint/hadolint/releases/download/v${HADOLINT_VERSION}/hadolint-linux-x86_64"
  echo "${HADOLINT_SHA256}  $tmp" | sha256sum -c - >/dev/null
  install -m 0755 "$tmp" /usr/local/bin/hadolint
  rm -f "$tmp"
fi
