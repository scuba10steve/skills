#!/usr/bin/env bash
# ReDeBug (Jang et al., IEEE S&P 2012), https://doi.org/10.1109/SP.2012.13:
# use a known fix as a seed for searching the authorized repository for sibling code.
# FIRE (Feng et al., USENIX Security 2024), https://www.usenix.org/conference/usenixsecurity24/presentation/feng-siyue:
# cheap candidate retrieval is distinct from semantic confirmation. This helper
# performs literal file discovery only, not either paper's detection algorithm.
set -euo pipefail
[[ $# -ge 4 && $3 == -- ]] || { echo 'Usage: find-variant-candidates.sh REPO FULL_COMMIT -- LITERAL_MARKER [MARKER...]' >&2; exit 2; }
repo=$1 rev=$2; shift 3
[[ $rev =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ && $(git -C "$repo" rev-parse --verify "$rev^{commit}") == "$rev" ]] || exit 2
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
: > "$tmp/results"
for marker in "$@"; do
    [[ -n $marker && $marker != *$'\n'* && $marker != *$'\r'* ]] || { echo 'Markers must be nonempty single lines' >&2; exit 2; }
    rc=0; git -C "$repo" grep -l -z -I -F -e "$marker" "$rev" -- > "$tmp/matches" || rc=$?
    [[ $rc == 0 || $rc == 1 ]] || exit 2
    # NUL-delimited path parsing preserves spaces, colons and newlines. No raw
    # source lines are emitted. Do not use credentials or secrets as markers.
    while IFS= read -r -d '' file; do
        [[ $file == "$rev:"* ]] || exit 2
        jq -nc --arg p "${file#"$rev:"}" --arg m "$marker" '{path:$p,marker:$m}' >> "$tmp/results"
    done < "$tmp/matches"
done
jq -s --arg rev "$rev" '{revision:$rev,scope:"literal matches in tracked nonbinary files; submodules and dynamic/semantic variants not covered",candidates:(unique|sort_by(.path,.marker)),outcome:"candidates-only"}' "$tmp/results"
