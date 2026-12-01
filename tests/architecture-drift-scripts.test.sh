#!/usr/bin/env bash
# Integration tests exercise actual Git objects and local commands, not just JSON gates.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
scripts="$root/skills/architecture-drift/scripts"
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
mkdir -p "$repo/ui" "$repo/api" "$repo/db"
cat > "$repo/contract.json" <<'JSON'
{"components":[{"id":"ui","name":"@demo/ui","manifest":"ui/package.json"},{"id":"api","name":"@demo/api","manifest":"api/package.json"},{"id":"db","name":"@demo/db","manifest":"db/package.json"}],"rules":[{"id":"no-db","kind":"forbid","from":"ui","to":"db","relation":"npm-dependency","source":"ADR-1"},{"id":"api-required","kind":"require","from":"ui","to":"api","relation":"npm-dependency","source":"ADR-2"}]}
JSON
printf '%s\n' '{"name":"@demo/ui","dependencies":{"@demo/api":"1.0.0"}}' > "$repo/ui/package.json"
printf '%s\n' '{"name":"@demo/api"}' > "$repo/api/package.json"
printf '%s\n' '{"name":"@demo/db"}' > "$repo/db/package.json"
b=$(commit base); collect="$scripts/collect-npm-architecture.sh"; review="$scripts/review-npm-architecture.sh"
printf 'docs\n' > "$repo/README"; good=$(commit docs)
check 'mechanically extracted dependency, both revisions' 0 '.baseline.edges[0].to=="api" and .candidate.edges[0].to=="api" and (.candidate.coverage|all(.[];.complete))' bash "$collect" "$repo" "$b" contract.json "$b" "$good"
check 'conforming actual manifests' 0 '.outcome=="direct-edges-conform"' bash "$review" "$repo" "$b" contract.json "$b" "$good"
printf '%s\n' '{"name":"@demo/ui","dependencies":{"@demo/api":"1.0.0"},"devDependencies":{"@demo/db":"1.0.0"}}' > "$repo/ui/package.json"; bad=$(commit drift)
check 'new forbidden dev dependency detected' 1 '.results[0].classification=="new"' bash "$review" "$repo" "$b" contract.json "$b" "$bad"
printf 'updated\n' > "$repo/README"; stillbad=$(commit docs2)
check 'existing violation remains blocked' 1 '.results[0].classification=="existing"' bash "$review" "$repo" "$b" contract.json "$bad" "$stillbad"
check 'resolved forbidden dependency' 0 '.results[0].classification=="resolved"' bash "$review" "$repo" "$b" contract.json "$bad" "$good"
printf '%s\n' '{"name":"@demo/ui"}' > "$repo/ui/package.json"; missing=$(commit missing)
check 'required dependency removed' 1 '.results[1].classification=="new"' bash "$review" "$repo" "$b" contract.json "$b" "$missing"
printf '%s\n' '{"name":"@demo/ui","dependencies":{"@demo/api":"1.0.0","alias":"npm:@demo/db@1"}}' > "$repo/ui/package.json"; alias=$(commit alias)
check 'alias makes manifest coverage unknown' 1 '.results[0].classification=="unknown"' bash "$review" "$repo" "$b" contract.json "$b" "$alias"
rm "$repo/ui/package.json"; gone=$(commit gone)
check 'missing manifest not treated as conformance' 1 '(.results|all(.[];.classification=="unknown"))' bash "$review" "$repo" "$b" contract.json "$b" "$gone"
printf '%s\n' 'invalid json' > "$repo/ui/package.json"; malformed=$(commit malformed)
check 'malformed manifest remains unknown' 1 '.results[0].classification=="unknown"' bash "$review" "$repo" "$b" contract.json "$b" "$malformed"
# Candidate tries to rewrite the contract: checker still uses the explicitly pinned approved commit.
printf '%s\n' '{"name":"@demo/ui","dependencies":{"@demo/api":"1.0.0","@demo/db":"1.0.0"}}' > "$repo/ui/package.json"
jq '.rules|=map(select(.id!="no-db"))' "$repo/contract.json" > "$tmp/new"; mv "$tmp/new" "$repo/contract.json"; rewritten=$(commit rewritten)
check 'candidate contract rewrite cannot hide violation' 1 '.results[0].id=="no-db" and .results[0].classification=="new"' bash "$review" "$repo" "$b" contract.json "$b" "$rewritten"
check 'unknown approved contract fails' 2 '' bash "$review" "$repo" "$b" missing.json "$b" "$good"
check 'symbolic ref instead of full commit refused' 2 '' bash "$collect" "$repo" HEAD contract.json "$b" "$good"
printf 'All %s integration tests passed.\n' "$count"
