#!/usr/bin/env bash
# Phase 11: GDPR and documentation. Read-only checks of the docs against the
# repository and the running CTs.
set -euo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

cd "$REPO_ROOT"
RGPD=docs/rgpd.md ARCHI=docs/architecture.md CTS=infra/proxmox/cts.list

# links_ok FILE: every relative Markdown link of FILE points to an existing file.
links_ok() {
  local file=$1 dir target bad=""
  dir=$(dirname "$file")
  while read -r target; do
    target=${target%%#*}
    [[ -z "$target" || "$target" =~ ^(https?|mailto): ]] && continue
    [[ -e "$dir/$target" ]] || bad+=" $target"
  done < <(grep -oP '\]\(\K[^)]+' "$file")
  [[ -z "$bad" ]] || { echo "$bad"; return 1; }
}

section "11.1 RGPD"
assert_file_nonempty "$RGPD" "$RGPD"
for art in 5-1-c 5-1-e 25 28 30 32-1-a 32-1-b 32-1-c 32-1-d 33; do
  assert_cmd "article $art mapped to measures" grep -q "^| \*\*$art\*\*" "$RGPD"
done
# Repo paths quoted in backticks (a Markdown backtick, not a shell expansion).
# shellcheck disable=SC2016
cited=$(grep -oP '`\K(ansible|infra|tests|docs|docker|\.github|\.pre-commit)[^`]*(?=`)' "$RGPD" | grep -v ' ' | sort -u)
missing=""
while read -r path; do
  [[ -e "$path" ]] || missing+=" $path"
done <<< "$cited"
n=$(wc -l <<< "$cited")
if [[ -z "$missing" ]]; then pass "the $n configuration files cited by the measures exist in the repo"; else fail "files cited but missing:$missing"; fi
# Every measure row (articles table) points to a file, or is a documented gap (⚠️) or a cross-reference.
bare=$(awk -F'|' '/^## / {in_table = /^## Correspondance/}
  in_table && /^\| (\*\*)?[0-9]+(-[0-9a-z]+)*(\*\*)? / && $5 !~ /`/ && $4 !~ /⚠️|Voir/' "$RGPD" | wc -l)
if (( bare == 0 )); then pass "every measure refers to a configuration file (or is a documented gap)"; else fail "$bare measure(s) without configuration file"; fi

section "11.2 Architecture"
assert_file_nonempty "$ARCHI" "$ARCHI"
blocks=$(grep -c '^```mermaid' "$ARCHI")
if (( blocks >= 3 )); then pass "$blocks Mermaid diagrams (network, flows, CI/CD, monitoring)"; else fail "only $blocks Mermaid diagram(s)"; fi
absent=""
for h in $(awk '!/^#/ && NF {print $2}' "$CTS") ansible-01; do
  grep -q "${h%-0[1-4]}" "$ARCHI" || absent+=" $h"
done
if [[ -z "$absent" ]]; then pass "every CT appears in the diagrams"; else fail "CTs missing from the diagrams:$absent"; fi
assert_cmd "draw.io export is valid XML" python3 -c "import xml.dom.minidom as m; m.parse('docs/architecture.drawio')"
assert_cmd "flow matrix present" grep -q '^## 5. Matrice des flux' "$ARCHI"

section "11.3 README"
for s in "Prérequis" "Déploiement pas à pas" "Services et URL" "Tests"; do
  assert_cmd "README: section « $s »" grep -q "^## $s" README.md
done
if out=$(links_ok README.md); then pass "README: every relative link resolves"; else fail "README: broken links:$out"; fi
assert_cmd "make deploy -> infra/proxmox/deploy.sh (dry run of make)" bash -c "make -n deploy | grep -q 'infra/proxmox/deploy.sh'"
assert_cmd "deploy.sh passes shellcheck" shellcheck -x infra/proxmox/deploy.sh
# cts.list must describe the running CTs exactly (otherwise a rebuild would differ).
diffs=""
while read -r ctid host ram disk opts; do
  [[ -z "$ctid" || "$ctid" == \#* ]] && continue
  conf=$(pct config "$ctid" 2>/dev/null) || { diffs+=" $ctid(absent)"; continue; }
  cores=$(grep -oP -- '--cores \K\d+' <<< "$opts" || echo 1)
  grep -qx "hostname: $host" <<< "$conf" && grep -qx "memory: $ram" <<< "$conf" \
    && grep -qx "cores: $cores" <<< "$conf" && grep -q "size=${disk}G" <<< "$conf" || diffs+=" $ctid"
done < "$CTS"
if [[ -z "$diffs" ]]; then pass "cts.list matches the running CTs (hostname, RAM, vCPU, disk)"; else fail "cts.list differs from:$diffs"; fi

section "11.4 Runbooks"
declare -A required=(
  ["docs/runbooks/corporate.md"]="## Bascule du load-balancer|## Ajouter un backend"
  ["docs/runbooks/shop.md"]="## Perte du maître BDD|### 3. Reconstruire l'ancien maître"
  ["docs/runbooks/sauvegarde-restauration.md"]="## Restaurer un CT depuis|## Restaurer la base de la boutique"
  ["docs/runbooks/ajout-boutique.md"]="## 2. Pour chaque nouvelle boutique|## Retirer une boutique"
)
for f in "${!required[@]}"; do
  IFS='|' read -r -a heads <<< "${required[$f]}"
  for h in "${heads[@]}"; do
    assert_cmd "$(basename "$f"): « ${h#\#* } »" grep -qF "$h" "$f"
  done
done
broken=""
for f in docs/*.md docs/runbooks/*.md; do
  out=$(links_ok "$f") || broken+=" $f:$out"
done
if [[ -z "$broken" ]]; then pass "every relative link of docs/ resolves"; else fail "broken links:$broken"; fi

summary
