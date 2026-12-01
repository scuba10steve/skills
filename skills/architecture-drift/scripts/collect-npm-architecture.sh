#!/usr/bin/env bash
# Software Reflexion Models (Murphy et al., FSE 1995), https://doi.org/10.1145/222124.222136:
# compare a declared high-level model with mechanically extracted relations.
# SemRef (Zhang et al., ICSE 2026), https://conf.researchr.org/details/icse-2026/icse-2026-research-track/72/Semantic-Enhanced-Automatic-Refinement-of-Architecture-Recovery-Results-Using-LLMs:
# keep structural extraction explicit and leave semantic refinement to review.
# Scope: direct dependency keys in mapped npm package.json files only; no runtime,
# source imports, transitive edges or LLM architecture recovery are inferred.
set -euo pipefail
[[ $# == 5 ]] || { echo 'Usage: collect-npm-architecture.sh REPO CONTRACT_COMMIT CONTRACT_PATH BASE_COMMIT HEAD_COMMIT' >&2; exit 2; }
repo=$1 contract=$2 path=$3 base=$4 head=$5
for rev in "$contract" "$base" "$head"; do
    [[ $rev =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ && $(git -C "$repo" rev-parse --verify "$rev^{commit}") == "$rev" ]] || exit 2
done
[[ -n $path && $path != /* && $path != *:* ]] || exit 2
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
git -C "$repo" show "$contract:$path" > "$tmp/contract" || exit 2
# One immutable approved contract is used for both snapshots. Each component
# maps a logical ID to an npm name and exact tracked manifest path.
jq -es '
  def str: type=="string" and test("\\S") and (test("[\u0000-\u001f]")|not);
  def unique_field($k): length==(map(.[$k])|unique|length);
  if length!=1 then error("expected one contract") else .[0] end |
  .components as $c | .rules as $r |
  ($c|type=="array" and length>0 and unique_field("id") and unique_field("name") and unique_field("manifest") and
    all(.[]; (.id|str) and (.name|str) and (.manifest|str and test("(^|/)package\\.json$") and (startswith("/")|not) and (contains(":")|not) and (test("(^|/)\\.\\.(/|$)")|not)))) and
  ($r|type=="array" and length>0 and unique_field("id") and all(.[]; (.id|str) and (.source|str) and (.kind=="require" or .kind=="forbid") and .relation=="npm-dependency" and (.from as $f|any($c[];.id==$f)) and (.to as $t|any($c[];.id==$t))))
' "$tmp/contract" >/dev/null || { echo 'Invalid npm architecture contract' >&2; exit 2; }
snapshot() {
    local rev=$1 dest=$2 component id name manifest
    : > "$tmp/manifests"
    while IFS= read -r component; do
        id=$(jq -r '.id' <<< "$component"); name=$(jq -r '.name' <<< "$component"); manifest=$(jq -r '.manifest' <<< "$component")
        if git -C "$repo" show "$rev:$manifest" > "$tmp/manifest" 2>/dev/null && jq -es --arg n "$name" '
          length==1 and (.[0]|type=="object" and .name==$n and
          ( [.dependencies,.devDependencies,.optionalDependencies,.peerDependencies] | all(.[]; .==null or (type=="object" and all(.[]; type=="string")))))' "$tmp/manifest" >/dev/null 2>&1; then
            jq -c --arg id "$id" --arg path "$manifest" '
              {id:$id,path:$path,complete:true,keys:([.dependencies,.devDependencies,.optionalDependencies,.peerDependencies]|map(.//{}|keys[])|unique),
                aliases:([.dependencies,.devDependencies,.optionalDependencies,.peerDependencies]|map(.//{}|to_entries[]|select(.value|startswith("npm:") or startswith("workspace:"))|.key)|unique)}' "$tmp/manifest" >> "$tmp/manifests"
        else
            jq -nc --arg id "$id" --arg path "$manifest" '{id:$id,path:$path,complete:false,keys:[],aliases:[]}' >> "$tmp/manifests"
        fi
    done < <(jq -c '.components[]' "$tmp/contract")
    jq -n --arg rev "$rev" --slurpfile contract "$tmp/contract" --slurpfile manifests "$tmp/manifests" '
      $contract[0] as $c | {revision:$rev,
        edges:[$manifests[] as $m | $c.components[] as $to | select($m.keys|index($to.name)!=null) |
          {from:$m.id,to:$to.id,relation:"npm-dependency",evidence:($rev+":"+$m.path+" dependency key "+$to.name)}],
        coverage:[$c.rules[] as $r | ($manifests[]|select(.id==$r.from)) as $m | ($manifests[]|select(.id==$r.to)) as $t |
          {rule:$r.id,complete:($m.complete and $t.complete and ($m.aliases|length)==0),
            evidence:($rev+":"+$m.path+" and "+$t.path+"; manifest-key scope; aliases/workspace protocols conservatively incomplete")}]}' > "$dest"
}
snapshot "$base" "$tmp/base"; snapshot "$head" "$tmp/head"
jq -n --arg contract "$contract" --slurpfile c "$tmp/contract" --slurpfile b "$tmp/base" --slurpfile h "$tmp/head" '{contract_revision:$contract,rules:$c[0].rules,baseline:$b[0],candidate:$h[0]}'
