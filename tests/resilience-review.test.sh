#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
resilience="$root/skills/resilience-review/scripts/check-resilience.sh"
base=$(printf 'b%.0s' {1..40}); head=$(printf 'c%.0s' {1..40})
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
r=$(jq -n --arg h "$head" '
    {revision:$h,scope:"local queue",invariant:"no duplicate accepted writes",hazards:
       (["dependency-failure","timeout","retry","partial-state","restart","rollback"] | map({id:.,applicability:(if .=="retry" or .=="timeout" then "applicable" else "not-applicable" end),rationale:"fixture assessment"})),
      control:{status:"pass",method:"test control",evidence:"log"},regression:{status:"pass",method:"test suite",evidence:"log"},
      scenarios:[{id:"s1",hazard:"retry",environment:"isolated-local",oracle:"single write",status:"pass",method:"test retry",evidence:"log",fault_observed:true,cleanup:"pass"},
        {id:"s2",hazard:"timeout",environment:"disposable-test",oracle:"bounded timeout",status:"pass",method:"test timeout",evidence:"log",fault_observed:true,cleanup:"pass"}]}')
rcase() { check "$1" "$2" "$3" "$4" "$resilience" - "$head"; }
rcase 'complete passing matrix' 0 '.outcome=="matrix-passing"' "$r"
rcase 'missing applicable scenario' 1 '.missing_scenarios==["timeout"]' "$(jq '.scenarios |= .[0:1]' <<< "$r")"
rcase 'unknown hazard' 1 '.unknown_hazards==["restart"]' "$(jq '(.hazards[] | select(.id=="restart") | .applicability)="unknown"' <<< "$r")"
rcase 'fault never observed' 1 '.failed_scenarios==["s1"]' "$(jq '.scenarios[0].fault_observed=false' <<< "$r")"
rcase 'cleanup failed' 1 '.failed_scenarios==["s1"]' "$(jq '.scenarios[0].cleanup="fail"' <<< "$r")"
rcase 'failed scenario' 1 '.failed_scenarios==["s1"]' "$(jq '.scenarios[0].status="fail"' <<< "$r")"
rcase 'healthy control failure' 1 '.control=="fail"' "$(jq '.control.status="fail"' <<< "$r")"
rcase 'regressions skipped' 1 '.regression=="skipped"' "$(jq '.regression.status="skipped"' <<< "$r")"
rcase 'additional applicable hazard not tested' 1 '.missing_scenarios==["concurrency"]' "$(jq '.hazards += [{id:"concurrency",applicability:"applicable",rationale:"fixture"}]' <<< "$r")"
rcase 'two scenarios for same hazard both required' 1 '.failed_scenarios==["s3"]' "$(jq '.scenarios += [(.scenarios[0] | .id="s3" | .status="fail")]' <<< "$r")"
rcase 'production environment refused' 2 '' "$(jq '.scenarios[0].environment="production"' <<< "$r")"
rcase 'missing hazard assessment' 2 '' "$(jq '.hazards |= .[1:]' <<< "$r")"
rcase 'duplicate hazard' 2 '' "$(jq '.hazards += [.hazards[0]]' <<< "$r")"
rcase 'duplicate scenario' 2 '' "$(jq '.scenarios += [.scenarios[0]]' <<< "$r")"
rcase 'scenario on non-applicable hazard' 2 '' "$(jq '.scenarios[0].hazard="rollback"' <<< "$r")"
rcase 'missing oracle' 2 '' "$(jq 'del(.scenarios[0].oracle)' <<< "$r")"
rcase 'stale resilience evidence' 2 '' "$(jq --arg b "$base" '.revision=$b' <<< "$r")"
rcase 'malformed resilience JSON' 2 '' 'null'
printf '%s\n' "$r" > "$tmp/resilience.json"
check 'resilience report file' 0 '.outcome=="matrix-passing"' '' "$resilience" "$tmp/resilience.json" "$head"
printf 'All %s tests passed.\n' "$count"
