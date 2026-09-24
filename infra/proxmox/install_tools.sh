#!/usr/bin/env bash
# Install the management toolchain on the Proxmox host (task 0.3).
# Idempotent: apt skips packages that are already installed.
set -euo pipefail

PACKAGES=(git gh ansible ansible-lint yamllint shellcheck jq pre-commit gitleaks)

apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "${PACKAGES[@]}"
