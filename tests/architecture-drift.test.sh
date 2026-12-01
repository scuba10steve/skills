#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
arch="$root/skills/architecture-drift/scripts/check-architecture.sh"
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
a=$(jq -n --arg c "$contract" --arg b "$base" --arg h "$head" '
    {contract_revision:$c,rules:[{id:"r1",kind:"forbid",from:"ui",to:"db",relation:"import",source:"ADR-1"},
      {id:"r2",kind:"require",from:"ui",to:"api",relation:"call",source:"ADR-2"}],
      baseline:{revision:$b,edges:[{from:"ui",to:"api",relation:"call",evidence:"base:5"}],coverage:[{rule:"r1",complete:true,evidence:"base graph"},{rule:"r2",complete:true,evidence:"base graph"}]},
      candidate:{revision:$h,edges:[{from:"ui",to:"api",relation:"call",evidence:"candidate:7"}],coverage:[{rule:"r1",complete:true,evidence:"candidate graph"},{rule:"r2",complete:true,evidence:"candidate graph"}]}}')
ac() { check "$1" "$2" "$3" "$4" "$arch" - "$contract" "$base" "$head"; }
edge='{from:"ui",to:"db",relation:"import",evidence:"candidate:11"}'
ac 'conforming direct edges' 0 '.outcome=="direct-edges-conform"' "$a"
ac 'new forbidden edge' 1 '.results[0].classification=="new"' "$(jq ".candidate.edges += [$edge]" <<< "$a")"
ac 'legacy violation remains blocked' 1 '.results[0].classification=="existing"' "$(jq ".baseline.edges += [$edge] | .candidate.edges += [$edge]" <<< "$a")"
ac 'resolved violation' 0 '.results[0].classification=="resolved"' "$(jq ".baseline.edges += [$edge]" <<< "$a")"
ac 'required relation removed' 1 '.results[1].classification=="new"' "$(jq '.candidate.edges=[]' <<< "$a")"
ac 'relation type matters' 1 '.results[1].candidate.state=="violated"' "$(jq '.candidate.edges[0].relation="import"' <<< "$a")"
ac 'incomplete candidate graph' 1 '.results[0].classification=="unknown"' "$(jq '.candidate.coverage[0].complete=false' <<< "$a")"
ac 'observed forbidden edge despite incomplete coverage' 1 '.results[0].candidate.state=="violated"' "$(jq ".candidate.coverage[0].complete=false | .candidate.edges += [$edge]" <<< "$a")"
ac 'unknown baseline blocks comparison' 1 '.results[0].classification=="baseline-unknown"' "$(jq '.baseline.coverage[0].complete=false' <<< "$a")"
ac 'duplicate rules' 2 '' "$(jq '.rules += [.rules[0]]' <<< "$a")"
ac 'empty contract' 2 '' "$(jq '.rules=[]' <<< "$a")"
ac 'missing coverage' 2 '' "$(jq '.candidate.coverage |= .[0:1]' <<< "$a")"
ac 'duplicate coverage' 2 '' "$(jq '.candidate.coverage += [.candidate.coverage[0]]' <<< "$a")"
ac 'stale snapshot' 2 '' "$(jq --arg b "$base" '.candidate.revision=$b' <<< "$a")"
ac 'stale contract' 2 '' "$(jq --arg b "$base" '.contract_revision=$b' <<< "$a")"
ac 'whitespace evidence' 2 '' "$(jq '.candidate.edges[0].evidence="  "' <<< "$a")"
ac 'malformed architecture JSON' 2 '' '{'
ac 'multiple JSON objects' 2 '' "$a $a"

printf '%s\n' "$a" > "$tmp/architecture.json"
check 'architecture report file' 0 '.outcome=="direct-edges-conform"' '' "$arch" "$tmp/architecture.json" "$contract" "$base" "$head"
printf 'All %s tests passed.\n' "$count"
