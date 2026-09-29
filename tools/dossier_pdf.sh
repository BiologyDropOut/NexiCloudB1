#!/usr/bin/env bash
# Generate the complete technical file of the PoC as a PDF (tools/dossier_pdf.py).
# Usage: tools/dossier_pdf.sh [output.pdf]   (default: ./NexiCloud-dossier-technique.pdf)
#
# The host has neither pip nor venv, and nothing is installed system-wide:
# ReportLab and Pillow wheels are fetched from PyPI into a user cache the
# first time (pure Python, plus the manylinux wheel of Pillow for this Python).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/nexicloud-dossier-pdf"
PYV=$(python3 -c 'import sys; print(f"cp{sys.version_info.major}{sys.version_info.minor}")')

log() { printf '[dossier_pdf] %s\n' "$*" >&2; }

# fetch <package> <regex of the wheel file name>
fetch() {
  local url
  url=$(curl -fsS "https://pypi.org/pypi/$1/json" | jq -r --arg re "$2" '.urls[] | select(.filename | test($re)) | .url' | head -n 1)
  [[ -n "$url" ]] || { log "no wheel for $1 ($2)"; exit 1; }
  curl -fsSL "$url" -o "$CACHE/wheel.whl"
  python3 -c "import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$CACHE/wheel.whl" "$CACHE/lib"
  rm -f "$CACHE/wheel.whl"
  log "installed $1 in $CACHE/lib"
}

if ! PYTHONPATH="$CACHE/lib" python3 -c 'import reportlab, PIL' 2>/dev/null; then
  mkdir -p "$CACHE/lib"
  fetch reportlab 'py3-none-any\.whl$'
  fetch charset-normalizer 'py3-none-any\.whl$'
  fetch pillow "$PYV-$PYV-manylinux.*x86_64\\.whl\$"
fi

PYTHONPATH="$CACHE/lib" python3 "$REPO_ROOT/tools/dossier_pdf.py" "${1:-NexiCloud-dossier-technique.pdf}"
