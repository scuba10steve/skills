#!/usr/bin/env bash
# Yuan et al. (OSDI 2014), https://www.usenix.org/conference/osdi14/technical-sessions/presentation/yuan,
# and Dossche & Coppens (USENIX Security 2024), https://www.usenix.org/conference/usenixsecurity24/presentation/dossche:
# demand explicit error-handling oracles and observed failures, not healthy-path success.
# Alvaro et al., Lineage-driven Fault Injection (SIGMOD 2015), https://doi.org/10.1145/2723372.2723711:
# cover each applicable hazard derived from the successful operation's dependencies.
# Li et al., Pilot Execution (NSDI 2026), https://www.usenix.org/conference/nsdi26/presentation/li-zhenyu:
# recovery and cleanup are separate obligations; never equate fault injection with recovery.
# Validate an isolated-test evidence matrix; does not inject faults or verify evidence.
set -euo pipefail
if [[ $# -ne 2 ]]; then echo 'Usage: check-resilience.sh <report.json|-> EXPECTED_REV' >&2; exit 2; fi
command -v jq >/dev/null 2>&1 || { echo 'jq is required' >&2; exit 2; }
if ! result=$(cat -- "$1" | jq -s --arg rev "$2" '
    def text: type == "string" and test("\\S");
    def revision: type == "string" and test("\\A(?:[0-9a-f]{40}|[0-9a-f]{64})\\z");
    def fields($keys): . as $o | type == "object" and all($keys[]; $o[.] | text);
    def unique_ids: length == (map(.id) | unique | length);
    def status: . == "pass" or . == "fail" or . == "unknown" or . == "skipped";
    def check: fields(["status","method","evidence"]) and (.status | status);
    ["dependency-failure","timeout","retry","partial-state","restart","rollback"] as $required |
    if length != 1 then error("expected exactly one JSON object") else .[0] end |
    if (fields(["scope","invariant"]) | not) or ($rev | revision | not) or .revision != $rev or
        (.control | check | not) or (.regression | check | not) or
        (.hazards | type == "array" and unique_ids and
          all(.[]; fields(["id","applicability","rationale"]) and
             (.applicability == "applicable" or .applicability == "not-applicable" or .applicability == "unknown")) | not)
    then error("invalid or stale matrix") else . end |
    (.hazards | map(.id)) as $ids |
    (.hazards | map(select(.applicability == "applicable") | .id)) as $applicable |
    if ($required - $ids | length) > 0 or ($applicable | length) == 0
    then error("missing required hazard assessment or no applicable hazard") else . end |
    if (.scenarios | type == "array" and length > 0 and unique_ids and
        all(.[]; fields(["id","hazard","environment","oracle","status","method","evidence","cleanup"]) and
          (.hazard as $h | $applicable | index($h) != null) and
          (.environment == "isolated-local" or .environment == "disposable-test") and
          (.status | status) and (.cleanup | status) and (.fault_observed | type == "boolean")) | not)
    then error("invalid scenario or unsafe environment") else . end |
    ($applicable - (.scenarios | map(.hazard) | unique)) as $missing |
    [.hazards[] | select(.applicability == "unknown") | .id] as $unknown |
    [.scenarios[] | select(.status != "pass" or .cleanup != "pass" or (.fault_observed | not)) | .id] as $failed |
    [.control, .regression | select(.status != "pass")] as $controls |
    {revision: $rev, missing_scenarios: $missing, unknown_hazards: $unknown, failed_scenarios: $failed,
      control: .control.status, regression: .regression.status,
      outcome: (if ($missing + $unknown + $failed + $controls | length) == 0 then "matrix-passing" else "blocked" end)}
'); then
    echo 'Invalid or stale resilience evidence' >&2
    exit 2
fi
printf '%s\n' "$result"
if ! jq -e '.outcome == "matrix-passing"' <<< "$result" >/dev/null; then exit 1; fi
