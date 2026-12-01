#!/usr/bin/env bash
# Integration tests exercise actual Git objects and local commands, not just JSON gates.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
scripts="$root/skills/security-variants/scripts"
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
printf 'validate_boundary [literal]\n' > "$repo/primary.txt"
printf 'validate_boundary\n' > "$repo/legacy file:1.txt"
printf 'validate_boundary\0binary' > "$repo/binary"
printf 'validate_boundary\n' > "$repo/$'placeholder'" # a filename containing punctuation
b=$(commit base)
printf 'guarded [literal]\n' > "$repo/primary.txt"
printf 'validate_boundary\n' > "$repo/new file.txt"
printf 'validate_boundary\n' > "$repo/"$'newline\nfile.txt'
h=$(commit head)
find="$scripts/find-variant-candidates.sh"; cmp="$scripts/compare-variant-candidates.sh"
check 'tracked text matches, binary skipped' 0 '(.candidates|length)==3 and (.candidates|all(.[];.path!="binary"))' bash "$find" "$repo" "$b" -- validate_boundary
check 'markers are literal, not regular expressions' 0 '.candidates==[{path:"primary.txt",marker:"[literal]"}]' bash "$find" "$repo" "$b" -- '[literal]'
check 'space and colon preserved in filename' 0 'any(.candidates[];.path=="legacy file:1.txt")' bash "$find" "$repo" "$h" -- validate_boundary
check 'newline preserved in filename' 0 'any(.candidates[];.path=="newline\nfile.txt")' bash "$find" "$repo" "$h" -- validate_boundary
check 'duplicates collapsed' 0 '(.candidates|length)==3' bash "$find" "$repo" "$b" -- validate_boundary validate_boundary
check 'new, removed, remaining candidates separated' 0 '(.new_matches|length)==2 and (.removed_matches|length)==1 and (.remaining_matches|length)==2 and .outcome=="classification-required"' bash "$cmp" "$repo" "$b" "$h" -- validate_boundary
check 'empty inventory is not proof' 0 '.candidates==[] and .outcome=="candidates-only"' bash "$find" "$repo" "$h" -- absent_marker
check 'empty marker refused' 2 '' bash "$find" "$repo" "$b" -- ''
check 'newline marker refused' 2 '' bash "$find" "$repo" "$b" -- $'a\nb'
check 'symbolic revision refused' 2 '' bash "$find" "$repo" HEAD -- validate_boundary
printf 'validate_boundary\n' > "$repo/untracked"
check 'untracked changes do not contaminate revision evidence' 0 'all(.candidates[];.path!="untracked")' bash "$find" "$repo" "$h" -- validate_boundary
# Turn the machine-collected inventory into an explicitly incomplete review ledger.
bash "$find" "$repo" "$h" -- validate_boundary > "$tmp/inventory"
prepare="$scripts/prepare-variant-ledger.sh"; gate="$scripts/check-variants.sh"
check 'collector inventory becomes unknown candidates, partial scope' 0 '(.candidates|length)==4 and all(.candidates[];.status=="unknown") and .areas[0].status=="partial"' bash "$prepare" "$tmp/inventory" "$h" TEST-1 'boundary validation' 'approved fix ref'
cp "$tmp/out" "$tmp/ledger"
check 'new ledger cannot pass without semantic review' 1 '.outcome=="blocked" and (.unresolved_candidates|length)==4' bash "$gate" "$tmp/ledger" "$h"
check 'stale inventory refused' 2 '' bash "$prepare" "$tmp/inventory" "$b" TEST-1 invariant fix
printf 'All %s integration tests passed.\n' "$count"
