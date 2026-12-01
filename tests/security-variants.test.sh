#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
variants="$root/skills/security-variants/scripts/check-variants.sh"
contract=$(printf 'a%.0s' {1..40}); base=$(printf 'b%.0s' {1..40}); head=$(printf 'c%.0s' {1..40})
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
count=0
check() {
    local label=$1 expected=$2 filter=$3 input=$4 rc=0
    shift 4
    printf '%s\n' "$input" | bash "$@" > "$tmp/out" 2> "$tmp/err" || rc=$?
    if [[ $rc != "$expected" ]] || { [[ -n $filter ]] && ! jq -e "$filter" "$tmp/out" >/dev/null; }; then
        printf 'FAIL: %s (expected %s, got %s)\n' "$label" "$expected" "$rc" >&2
        cat "$tmp/out" "$tmp/err" >&2
        exit 1
    fi
    count=$((count+1))
    printf 'ok %s - %s\n' "$count" "$label"
}
v=$(jq -n --arg h "$head" '
    {revision:$h,seed:{id:"issue-1",invariant:"only authorized operations",fix_evidence:"commit and local regression"},
     areas:[{id:"api",scope:"api/",status:"complete",method:"local reference inventory",evidence:"inventory log"}],
     candidates:[{id:"v1",area:"api",location:"api/a:10",status:"protected",evidence:"local review",
       denied_check:{status:"pass",method:"test deny",evidence:"fixture log"},allowed_check:{status:"pass",method:"test allow",evidence:"fixture log"}},
       {id:"v2",area:"api",location:"api/b:10",status:"not-equivalent",evidence:"different contract"}]}')
vc() { check "$1" "$2" "$3" "$4" "$variants" - "$head"; }
vc 'protected and not-equivalent variants' 0 '.by_status.protected==1 and .by_status["not-equivalent"]==1' "$v"
vc 'no candidates within inspected scope' 0 '.candidates==0' "$(jq '.candidates=[]' <<< "$v")"
vc 'unfixed variant' 1 '.unresolved_candidates==["v1"]' "$(jq '.candidates[0].status="unfixed"' <<< "$v")"
vc 'unknown candidate' 1 '.unresolved_candidates==["v1"]' "$(jq '.candidates[0].status="unknown"' <<< "$v")"
vc 'partial area even with no candidates' 1 '.incomplete_areas==["api"]' "$(jq '.areas[0].status="partial" | .candidates=[]' <<< "$v")"
vc 'unknown area coverage' 1 '.incomplete_areas==["api"]' "$(jq '.areas[0].status="unknown"' <<< "$v")"
vc 'denied check skipped' 1 '.unresolved_candidates==["v1"]' "$(jq '.candidates[0].denied_check.status="skipped"' <<< "$v")"
vc 'allowed behavior regressed' 1 '.unresolved_candidates==["v1"]' "$(jq '.candidates[0].allowed_check.status="fail"' <<< "$v")"
vc 'missing protected check' 2 '' "$(jq 'del(.candidates[0].allowed_check)' <<< "$v")"
vc 'candidate outside declared scope' 2 '' "$(jq '.candidates[0].area="other"' <<< "$v")"
vc 'duplicate candidate IDs' 2 '' "$(jq '.candidates[1].id="v1"' <<< "$v")"
vc 'duplicate candidate locations' 2 '' "$(jq '.candidates[1].location=.candidates[0].location' <<< "$v")"
vc 'empty scope' 2 '' "$(jq '.areas=[] | .candidates=[]' <<< "$v")"
vc 'missing seed evidence' 2 '' "$(jq 'del(.seed.fix_evidence)' <<< "$v")"
vc 'stale variant report' 2 '' "$(jq --arg b "$base" '.revision=$b' <<< "$v")"
vc 'invalid status' 2 '' "$(jq '.candidates[0].status="safe"' <<< "$v")"
vc 'malformed variant JSON' 2 '' '[]'

printf '%s\n' "$v" > "$tmp/variants.json"
check 'variant report file' 0 '.outcome=="complete-within-declared-scope"' '' "$variants" "$tmp/variants.json" "$head"
printf 'All %s tests passed.\n' "$count"
