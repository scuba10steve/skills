#!/usr/bin/env bash
# Alvaro et al. (SIGMOD 2015), https://doi.org/10.1145/2723372.2723711:
# attach a scenario to a specific applicable hazard, keeping untested hazards visible.
# Pilot Execution (Li et al., NSDI 2026), https://www.usenix.org/conference/nsdi26/presentation/li-zhenyu:
# preserve recovery and cleanup observations even when an experiment fails.
set -euo pipefail
[[ $# == 2 ]] || { echo 'Usage: append-scenario.sh MATRIX.json RUN.json' >&2; exit 2; }
if ! jq -en --slurpfile m "$1" --slurpfile r "$2" '
 if ($m|length)!=1 or ($r|length)!=1 then error("expected one matrix and one run") else . end |
 $m[0] as $m | $r[0] as $r | $r.scenario as $s |
 if ($m.revision != $r.revision) or ($s|type!="object") or ($s.id|type!="string" or length==0) or
    ($m.scenarios|type!="array") or any($m.scenarios[];.id==$s.id) or
    (any($m.hazards[];.id==$s.hazard and .applicability=="applicable")|not)
 then error("stale, duplicate or non-applicable scenario") else $m|.scenarios += [$s] end
'; then exit 2; fi
