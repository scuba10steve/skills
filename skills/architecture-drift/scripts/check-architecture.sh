#!/usr/bin/env bash
# Murphy, Notkin & Sullivan, Software Reflexion Models (FSE 1995),
# https://doi.org/10.1145/222124.222136: compare intended and observed relations,
# including missing required and unexpected forbidden edges.
# Goldstein & Segall (ICSE 2015), https://research.ibm.com/publications/automatic-and-continuous-software-architecture-validation:
# distinguish introduced, existing and resolved violations on every revision.
# SemRef (Zhang et al., ICSE 2026): combine structural evidence with semantic
# review; do not infer semantic conformance from this direct-edge checker.
# https://conf.researchr.org/details/icse-2026/icse-2026-research-track/72/Semantic-Enhanced-Automatic-Refinement-of-Architecture-Recovery-Results-Using-LLMs
# Evaluate declared direct architecture edges; does not extract or verify source graphs.
set -euo pipefail
if [[ $# -ne 4 ]]; then
    echo 'Usage: check-architecture.sh <report.json|-> CONTRACT_REV BASE_REV CANDIDATE_REV' >&2
    exit 2
fi
command -v jq >/dev/null 2>&1 || { echo 'jq is required' >&2; exit 2; }
if ! result=$(cat -- "$1" | jq -s --arg contract "$2" --arg base "$3" --arg head "$4" '
    def text: type == "string" and test("\\S");
    def revision: type == "string" and test("\\A(?:[0-9a-f]{40}|[0-9a-f]{64})\\z");
    def fields($keys): . as $o | type == "object" and all($keys[]; $o[.] | text);
    def unique_ids($key): length == (map(.[$key]) | unique | length);
    def snapshot($rev; $ids):
        type == "object" and .revision == $rev and
        (.edges | type == "array" and all(.[]; fields(["from","to","relation","evidence"]))) and
        (.coverage | type == "array" and unique_ids("rule") and
            all(.[]; fields(["rule","evidence"]) and (.complete | type == "boolean")) and
            (map(.rule) | sort) == $ids);
    def evaluate($snap; $rule):
        [$snap.edges[] | select(.from == $rule.from and .to == $rule.to and .relation == $rule.relation)] as $matches |
        ($snap.coverage[] | select(.rule == $rule.id)) as $coverage |
        {state: (if $rule.kind == "forbid" and ($matches | length) > 0 then "violated"
            elif ($coverage.complete | not) then "unknown"
            elif $rule.kind == "require" and ($matches | length) == 0 then "violated"
            else "conformant" end), matches: $matches, coverage: $coverage};
    if length != 1 then error("expected exactly one JSON object") else .[0] end |
    if type != "object" or ([$contract,$base,$head] | all(.[]; revision) | not) or .contract_revision != $contract or
        (.rules | type == "array" and length > 0 and unique_ids("id") and
         all(.[]; fields(["id","kind","from","to","relation","source"]) and (.kind == "forbid" or .kind == "require")) | not)
    then error("invalid or stale architecture contract") else . end |
    ( .rules | map(.id) | sort ) as $ids |
    if (.baseline | snapshot($base; $ids) | not) or (.candidate | snapshot($head; $ids) | not)
    then error("invalid or stale snapshot/coverage") else . end |
    . as $report | [ .rules[] as $r | evaluate($report.baseline; $r) as $b | evaluate($report.candidate; $r) as $c |
        {id: $r.id, rule: $r, baseline: $b, candidate: $c,
         classification: (if $c.state == "unknown" then "unknown"
           elif $b.state == "unknown" then "baseline-unknown"
           elif $c.state == "violated" then (if $b.state == "violated" then "existing" else "new" end)
           elif $b.state == "violated" then "resolved" else "conformant" end)} ] as $results |
    {contract_revision: $contract, baseline_revision: $base, candidate_revision: $head, results: $results,
     outcome: (if all($results[]; .classification == "resolved" or .classification == "conformant") then "direct-edges-conform" else "blocked" end)}
'); then
    echo 'Invalid or stale architecture evidence' >&2
    exit 2
fi
printf '%s\n' "$result"
if ! jq -e '.outcome == "direct-edges-conform"' <<< "$result" >/dev/null; then exit 1; fi
