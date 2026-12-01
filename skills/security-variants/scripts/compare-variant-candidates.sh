#!/usr/bin/env bash
# Similar but Patched Code Considered Harmful (ICSE 2025),
# https://conf.researchr.org/details/icse-2025/icse-2025-research-track/175/Similar-but-Patched-Code-Considered-Harmful-The-Impact-of-Similar-but-Patched-Code:
# a textual match may already be protected. Compare discovery inventories across
# revisions, but never classify a match as vulnerable or fixed based on presence.
set -euo pipefail
[[ $# -ge 5 && $4 == -- && $2 != "$3" ]] || { echo 'Usage: compare-variant-candidates.sh REPO BASE_COMMIT HEAD_COMMIT -- MARKER [MARKER...]' >&2; exit 2; }
repo=$1 base=$2 head=$3; shift 4
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
bash "$here/find-variant-candidates.sh" "$repo" "$base" -- "$@" > "$tmp/base" || exit 2
bash "$here/find-variant-candidates.sh" "$repo" "$head" -- "$@" > "$tmp/head" || exit 2
jq -n --slurpfile b "$tmp/base" --slurpfile h "$tmp/head" '$b[0] as $b|$h[0] as $h|
 {baseline_revision:$b.revision,candidate_revision:$h.revision,scope:$h.scope,
   new_matches:($h.candidates-$b.candidates),removed_matches:($b.candidates-$h.candidates),
   remaining_matches:[$h.candidates[]|select(. as $i|$b.candidates|index($i)!=null)],
   outcome:"classification-required",limitation:"Removed text does not establish repair; remaining text does not establish vulnerability"}'
