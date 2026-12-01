#!/usr/bin/env bash
# FIRE (Feng et al., USENIX Security 2024), https://www.usenix.org/conference/usenixsecurity24/presentation/feng-siyue:
# keep candidates from cheap retrieval available for semantic validation.
# Similar but Patched Code Considered Harmful (ICSE 2025): start every candidate
# as unknown, because syntactic similarity alone cannot establish vulnerability.
# https://conf.researchr.org/details/icse-2025/icse-2025-research-track/175/Similar-but-Patched-Code-Considered-Harmful-The-Impact-of-Similar-but-Patched-Code
set -euo pipefail
[[ $# == 5 ]] || { echo 'Usage: prepare-variant-ledger.sh INVENTORY.json EXPECTED_COMMIT SEED_ID INVARIANT FIX_EVIDENCE' >&2; exit 2; }
if ! jq -es --arg rev "$2" --arg seed "$3" --arg inv "$4" --arg fix "$5" '
  def text: type=="string" and test("\\S");
  if length!=1 or ($rev|test("\\A(?:[0-9a-f]{40}|[0-9a-f]{64})\\z")|not) or ([$seed,$inv,$fix]|all(.[];text)|not) then error("invalid ledger inputs") else .[0] end |
  if .revision!=$rev or .outcome!="candidates-only" or (.scope|text|not) or
     (.candidates|type!="array" or any(.[]; (.path|text|not) or (.marker|text|not))) then error("invalid or stale candidate inventory") else . end |
  {revision:$rev,seed:{id:$seed,invariant:$inv,fix_evidence:$fix},
   areas:[{id:"literal-search",scope:.scope,status:"partial",method:"git grep literal candidate inventory",evidence:"Semantic review, omitted paths and applicability still require review"}],
   candidates:(.candidates|group_by(.path)|map({id:("path:"+.[0].path),area:"literal-search",location:.[0].path,status:"unknown",evidence:("Literal markers: "+(map(.marker)|unique|tojson))}))}
' < "$1"; then exit 2; fi
