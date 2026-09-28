#!/usr/bin/env bash
# Markdown changelog from the Conventional Commits of the repository (task 12.2).
# Usage: tools/changelog.sh [<from>..<to>]   (default: the whole history up to HEAD)
# Commits are grouped by phase tag, then by type (feat, fix, test, docs, ci…).
set -euo pipefail

range=${1:-HEAD}
declare -A title=([feat]="Fonctionnalités" [fix]="Corrections" [test]="Tests" [docs]="Documentation"
                  [ci]="Intégration continue" [chore]="Maintenance" [refactor]="Refactoring" [other]="Autres")
order=(feat fix test docs ci chore refactor other)

# Phase tags in chronological order: each section lists the commits since the previous tag.
mapfile -t tags < <(git tag --list 'phase-*' --sort=creatordate)
prev=""
sections=()
for t in "${tags[@]}" "${range##*..}"; do
  [[ "$t" == "${prev}" ]] && continue
  sections+=("${prev:+$prev..}$t|$t")
  prev=$t
done

echo "# Changelog"
for s in "${sections[@]}"; do
  rng=${s%%|*} name=${s##*|}
  [[ -z "$(git log --format=%h "$rng" 2>/dev/null)" ]] && continue
  [[ "$name" == HEAD ]] && name="Phase 12 : reproductibilité et release"
  printf '\n## %s\n' "$name"
  for type in "${order[@]}"; do
    lines=$(git log --reverse --format='%s|%h' "$rng" | awk -F'|' -v t="$type" '
      { match($1, /^[a-z]+/); ty = substr($1, RSTART, RLENGTH)
        if (ty !~ /^(feat|fix|test|docs|ci|chore|refactor)$/) ty = "other"
        if (ty == t) { sub(/^[a-z]+(\([^)]*\))?: /, "", $1); printf "- %s (`%s`)\n", $1, $2 } }')
    [[ -n "$lines" ]] && printf '\n### %s\n\n%s\n' "${title[$type]}" "$lines"
  done
done
