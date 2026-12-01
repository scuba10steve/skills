#!/usr/bin/env bash
# ReDeBug (Jang et al., IEEE S&P 2012), https://doi.org/10.1109/SP.2012.13:
# track every candidate and audited area rather than treating the first fix as closure.
# FIRE (Feng et al., USENIX Security 2024), https://www.usenix.org/conference/usenixsecurity24/presentation/feng-siyue:
# separate candidate retrieval from classification; unknown/partial scope blocks closure.
# Similar but Patched Code Considered Harmful (ICSE 2025): require positive
# evidence of protection and preserved legitimate behavior instead of flagging
# all syntactically similar code as vulnerable.
# https://conf.researchr.org/details/icse-2025/icse-2025-research-track/175/Similar-but-Patched-Code-Considered-Harmful-The-Impact-of-Similar-but-Patched-Code
# Validate a declared coverage ledger, not source semantics or vulnerability absence.
set -euo pipefail
if [[ $# -ne 2 ]]; then echo 'Usage: check-variants.sh <report.json|-> EXPECTED_REV' >&2; exit 2; fi
command -v jq >/dev/null 2>&1 || { echo 'jq is required' >&2; exit 2; }
if ! result=$(cat -- "$1" | jq -s --arg rev "$2" '
    def text: type == "string" and test("\\S");
    def revision: type == "string" and test("\\A(?:[0-9a-f]{40}|[0-9a-f]{64})\\z");
    def fields($keys): . as $o | type == "object" and all($keys[]; $o[.] | text);
    def unique_ids($key): length == (map(.[$key]) | unique | length);
    def check_status: . == "pass" or . == "fail" or . == "unknown" or . == "skipped";
    def check: fields(["status","method","evidence"]) and (.status | check_status);
    if length != 1 then error("expected exactly one JSON object") else .[0] end |
    if type != "object" or ($rev | revision | not) or .revision != $rev or
        (.seed | fields(["id","invariant","fix_evidence"]) | not) or
        (.areas | type == "array" and length > 0 and unique_ids("id") and
          all(.[]; fields(["id","scope","status","method","evidence"]) and (.status == "complete" or .status == "partial" or .status == "unknown")) | not)
    then error("invalid or stale seed/scope") else . end |
    (.areas | map(.id)) as $ids |
    if (.candidates | type == "array" and unique_ids("id") and unique_ids("location") and
        all(.[]; fields(["id","area","location","status","evidence"]) and
          (.area as $a | $ids | index($a) != null) and
          (.status == "protected" or .status == "not-equivalent" or .status == "unfixed" or .status == "unknown") and
          (if .status == "protected" then (.denied_check | check) and (.allowed_check | check) else true end)) | not)
    then error("invalid candidate ledger") else . end |
    [.areas[] | select(.status != "complete") | .id] as $incomplete |
    [.candidates[] | select(.status == "unfixed" or .status == "unknown" or
        (.status == "protected" and (.denied_check.status != "pass" or .allowed_check.status != "pass"))) | .id] as $unresolved |
    {revision: $rev, areas: (.areas | length), candidates: (.candidates | length),
      by_status: (.candidates | group_by(.status) | map({key: .[0].status, value: length}) | from_entries),
      incomplete_areas: $incomplete, unresolved_candidates: $unresolved,
      outcome: (if ($incomplete + $unresolved | length) == 0 then "complete-within-declared-scope" else "blocked" end)}
'); then
    echo 'Invalid or stale variant evidence' >&2
    exit 2
fi
printf '%s\n' "$result"
if ! jq -e '.outcome == "complete-within-declared-scope"' <<< "$result" >/dev/null; then exit 1; fi
