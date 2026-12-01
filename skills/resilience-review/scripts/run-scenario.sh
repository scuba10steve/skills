#!/usr/bin/env bash
# Yuan et al. (OSDI 2014), https://www.usenix.org/conference/osdi14/technical-sessions/presentation/yuan,
# and Dossche & Coppens (USENIX Security 2024), https://www.usenix.org/conference/usenixsecurity24/presentation/dossche:
# require explicit fault observation and an error-handling oracle, separately from exit status.
# Pilot Execution (Li et al., NSDI 2026), https://www.usenix.org/conference/nsdi26/presentation/li-zhenyu:
# a recovery action has its own correctness and cleanup obligations. This is a
# bounded local test adapter, not the paper's production simulation framework.
set -euo pipefail
[[ $# -ge 9 && $7 == --isolated-local && $8 == -- ]] || { echo 'Usage: run-scenario.sh REPO FULL_COMMIT ID HAZARD ORACLE SECONDS --isolated-local -- COMMAND [ARG...]' >&2; exit 2; }
repo=$1 rev=$2 id=$3 hazard=$4 oracle=$5 seconds=$6; shift 8
[[ $rev =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ && -n $id && -n $hazard && -n $oracle && $seconds =~ ^[1-9][0-9]{0,3}$ ]] || exit 2
command -v jq >/dev/null 2>&1 || { echo "jq is required" >&2; exit 2; }
limiter=$(command -v timeout || command -v gtimeout) || { echo 'GNU timeout or gtimeout required' >&2; exit 2; }
clean_at() {
    local status
    [[ $(git -C "$repo" rev-parse --verify HEAD) == "$rev" ]] || return 1
    status=$(git -C "$repo" status --porcelain --untracked-files=all --ignore-submodules=none) || return 1
    [[ -z $status ]]
}
clean_at || { echo 'Expected clean pinned test checkout' >&2; exit 2; }
# The explicit isolation acknowledgement is not a sandbox. Review the exact test
# argv and enforce network/credential isolation outside this script. Never run
# production fault injection, arbitrary downloaded code or report-supplied commands.
umask 077
logs=$(mktemp -d "${TMPDIR:-/tmp}/resilience-check.XXXXXXXX")
logs=$(cd "$logs" && pwd -P)
rc=0
(cd "$repo" && RESILIENCE_OBSERVATION="$logs/observation.json" "$limiter" -k 5s "${seconds}s" "$@") > "$logs/test.log" 2>&1 || rc=$?
clean=true; clean_at || clean=false
# An approved local test adapter writes observed booleans after its assertions and
# teardown. Missing/malformed observation is unknown even when command exits zero.
obs=null
if [[ -f $logs/observation.json && ! -L $logs/observation.json ]]; then
    obs=$(jq -cs 'if length==1 and (.[0]|type=="object" and ([.fault_observed,.oracle_passed,.cleanup_passed]|all(.[];type=="boolean"))) then .[0]|{fault_observed,oracle_passed,cleanup_passed} else null end' "$logs/observation.json" 2>/dev/null) || obs=null
fi
result=$(jq -n --arg rev "$rev" --arg id "$id" --arg hazard "$hazard" --arg oracle "$oracle" --arg logs "$logs" --argjson rc "$rc" --argjson obs "$obs" --argjson clean "$clean" '
 {revision:$rev,exit_code:$rc,scenario:{id:$id,hazard:$hazard,environment:"isolated-local",oracle:$oracle,
  status:(if $rc!=0 or ($clean|not) or ($obs.oracle_passed==false) then "fail" elif $obs==null or ($obs.fault_observed|not) then "unknown" else "pass" end),
  method:"approved bounded local test adapter; observations require review",evidence:($logs+"/test.log"),
  fault_observed:($obs.fault_observed==true),cleanup:(if ($clean|not) or $obs.cleanup_passed==false then "fail" elif $obs.cleanup_passed==true then "pass" else "unknown" end)},
  limitation:"Adapter reports observations; inspect test, log and teardown. Checkout cleanliness does not prove isolation or cleanup of external resources."}')
printf '%s\n' "$result"
jq -e '.scenario.status=="pass" and .scenario.fault_observed and .scenario.cleanup=="pass"' <<< "$result" >/dev/null
