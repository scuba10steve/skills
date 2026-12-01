#!/usr/bin/env bash
# Yuan et al. (OSDI 2014), https://www.usenix.org/conference/osdi14/technical-sessions/presentation/yuan:
# explicitly assess nonfatal error handling instead of testing only successful calls.
# Alvaro et al., Lineage-driven Fault Injection (SIGMOD 2015), https://doi.org/10.1145/2723372.2723711:
# a hazard list is the starting point for deriving faults from required dependencies.
# The taxonomy below is a practical local design, not a formal lineage solver.
set -euo pipefail
[[ $# == 4 ]] || { echo 'Usage: init-matrix.sh REPO FULL_COMMIT SCOPE INVARIANT' >&2; exit 2; }
[[ $2 =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ && $(git -C "$1" rev-parse --verify "$2^{commit}") == "$2" && -n $3 && -n $4 ]] || exit 2
jq -n --arg rev "$2" --arg scope "$3" --arg inv "$4" '
  def pending: {status:"unknown",method:"not run",evidence:"pending"};
  {revision:$rev,scope:$scope,invariant:$inv,control:pending,regression:pending,
   hazards:(["dependency-failure","timeout","retry","partial-state","restart","rollback"]|map({id:.,applicability:"unknown",rationale:"requires assessment against operation contract"})),scenarios:[]}'
