#!/usr/bin/env bash
# Integration tests exercise actual Git objects and local commands, not just JSON gates.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
scripts="$root/skills/resilience-review/scripts"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export TMPDIR="$tmp"
repo="$tmp/repo"
git init -q "$repo"
git -C "$repo" config user.name 'Fixture'
git -C "$repo" config user.email 'fixture@example.invalid'
git -C "$repo" config commit.gpgsign false
commit() { git -C "$repo" add -A; git -C "$repo" commit -qm "$1"; git -C "$repo" rev-parse HEAD; }
count=0
check() {
    local label=$1 want=$2 filter=$3 rc=0
    shift 3
    "$@" > "$tmp/out" 2> "$tmp/err" || rc=$?
    if [[ $rc != "$want" ]] || { [[ -n $filter ]] && ! jq -e "$filter" "$tmp/out" >/dev/null; }; then
        printf 'FAIL: %s expected %s got %s\n' "$label" "$want" "$rc" >&2
        cat "$tmp/out" "$tmp/err" >&2; exit 1
    fi
    count=$((count+1)); printf 'ok %s - %s\n' "$count" "$label"
}
# Local recovery fixture: stage a write, deliberately fail its dependency, and
# require stage cleanup/no committed side effect. No external resources involved.
cat > "$repo/fixture.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
operation() { printf 'staged\n' > "$stage/pending"; if ! false; then rm "$stage/pending"; return 7; fi; mv "$stage/pending" "$stage/committed"; }
rc=0; operation || rc=$?
[[ $rc == 7 && ! -e $stage/pending && ! -e $stage/committed ]]
rm -rf "$stage"; [[ ! -e $stage ]]
printf '%s\n' '{"fault_observed":true,"oracle_passed":true,"cleanup_passed":true}' > "$RESILIENCE_OBSERVATION"
SH
h=$(commit fixture)
init="$scripts/init-matrix.sh"; run="$scripts/run-scenario.sh"; append="$scripts/append-scenario.sh"; gate="$scripts/check-resilience.sh"
check 'matrix starts unknown, never passing by default' 0 '(.hazards|length)==6 and (.hazards|all(.[];.applicability=="unknown")) and .control.status=="unknown"' bash "$init" "$repo" "$h" scope invariant
jq '(.hazards[]|select(.id=="partial-state")|.applicability)="applicable" | (.hazards[]|select(.id!="partial-state")|.applicability)="not-applicable" | .control.status="pass" | .regression.status="pass"' "$tmp/out" > "$tmp/matrix"
scenario() { bash "$run" "$repo" "$h" s1 partial-state 'no committed side effect' 5 --isolated-local -- "$@"; }
check 'actual isolated fault/recovery fixture passes' 0 '.scenario.status=="pass" and .scenario.fault_observed and .scenario.cleanup=="pass"' scenario bash fixture.sh
cp "$tmp/out" "$tmp/run"
check 'append observed scenario to applicable hazard' 0 '.scenarios|length==1' bash "$append" "$tmp/matrix" "$tmp/run"
cp "$tmp/out" "$tmp/filled"
check 'collected scenario flows into existing gate' 0 '.outcome=="matrix-passing"' bash "$gate" "$tmp/filled" "$h"
check 'duplicate scenario refused' 2 '' bash "$append" "$tmp/filled" "$tmp/run"
jq '.revision="stale"' "$tmp/run" > "$tmp/stale"
check 'stale observation refused' 2 '' bash "$append" "$tmp/matrix" "$tmp/stale"
jq '.scenario.hazard="retry"' "$tmp/run" > "$tmp/nonapp"
check 'scenario for non-applicable hazard refused' 2 '' bash "$append" "$tmp/matrix" "$tmp/nonapp"
check 'zero exit without observation is unknown' 1 '.scenario.status=="unknown" and (.scenario.fault_observed|not)' scenario true
check 'malformed observation is unknown' 1 '.scenario.status=="unknown"' scenario bash -c 'echo broken > "$RESILIENCE_OBSERVATION"'
check 'fault not triggered remains unknown' 1 '.scenario.status=="unknown"' scenario bash -c 'echo "{\"fault_observed\":false,\"oracle_passed\":true,\"cleanup_passed\":true}" > "$RESILIENCE_OBSERVATION"'
check 'failed oracle blocks' 1 '.scenario.status=="fail"' scenario bash -c 'echo "{\"fault_observed\":true,\"oracle_passed\":false,\"cleanup_passed\":true}" > "$RESILIENCE_OBSERVATION"'
check 'failed teardown blocks despite passing oracle' 1 '.scenario.cleanup=="fail"' scenario bash -c 'echo "{\"fault_observed\":true,\"oracle_passed\":true,\"cleanup_passed\":false}" > "$RESILIENCE_OBSERVATION"'
check 'nonzero command blocks' 1 '.scenario.status=="fail" and .exit_code==1' scenario false
check 'timeout blocks' 1 '.exit_code==124 and .scenario.status=="fail"' bash "$run" "$repo" "$h" s1 partial-state invariant 1 --isolated-local -- bash -c 'sleep 2'
check 'no isolation acknowledgement refused' 2 '' bash "$run" "$repo" "$h" s1 partial-state invariant 5 --production -- true
check 'unexpected tracked edit blocks' 1 '.scenario.status=="fail" and .scenario.cleanup=="fail"' scenario bash -c 'echo changed >> fixture.sh'
check 'dirty checkout refused before running' 2 '' scenario true
printf 'All %s integration tests passed.\n' "$count"
