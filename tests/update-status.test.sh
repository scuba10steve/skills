#!/usr/bin/env bash
set -uo pipefail

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/update-status-test.XXXXXX")"
TMPROOT="$(cd "$TMPROOT" && pwd)"
trap 'rm -rf "$TMPROOT"' EXIT
export HOME="$TMPROOT/home dir"
export TMPDIR="$TMPROOT/tmp dir"
mkdir -p "$HOME" "$TMPDIR"

SCRIPT_DIR="$( cd "$(dirname "${BASH_SOURCE[0]}")" && pwd )"
SCRIPT="$SCRIPT_DIR/../skills/update/scripts/update-status.sh"

PASS=0
FAIL=0

assert_eq() {
    local label="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        PASS=$((PASS + 1))
        printf '  ok  %s\n' "$label"
    else
        FAIL=$((FAIL + 1))
        printf '  FAIL %s\n    expected: %q\n    actual:   %q\n' "$label" "$expected" "$actual"
    fi
}

reset_home() { rm -rf "$HOME"; mkdir -p "$HOME"; }

OUT="" RC=0
run_status_raw() {
    rm -rf "$TMPDIR"; mkdir -p "$TMPDIR"
    OUT=$(bash "$SCRIPT" "$@" 2>/dev/null); RC=$?
}
run_status() { UPDATE_REMOTE="$REMOTE" run_status_raw "$@"; }
q() { printf '%s' "$OUT" | jq -r "$1"; }

g() {
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_TERMINAL_PROMPT=0 \
    GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.invalid \
    GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.invalid \
    GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z" \
    git -c core.ignorecase=false -c init.defaultBranch=main -c commit.gpgsign=false -c tag.gpgsign=false "$@"
}

REMOTE="$TMPROOT/fixtures/pack"
NOTAGS="$TMPROOT/fixtures/notags"
mkdir -p "$REMOTE" "$NOTAGS"

write_manifest() { printf '{"name":"skills","version":"%s"}\n' "$1" > plugin.json; }

(
    cd "$REMOTE" || exit 1
    g init -q -b main .
    mkdir -p skills/rfr skills/pr
    write_manifest 0.4.0
    echo readme > README.md; echo rfr > skills/rfr/SKILL.md; echo pr > skills/pr/SKILL.md
    g add -A; g commit -q -m "baseline"; g tag v0.4.0
    echo r2 >> README.md; g add -A
    g commit -q -m "$(printf 'docs: "quoted" \\ back\ttab \303\274n\303\257')"; g tag nightly
    echo r3 >> skills/rfr/SKILL.md; g add -A; g commit -q -m "rfr change"
    write_manifest 0.5.0; g add -A; g commit -q -m "release 0.5.0"; g tag -a v0.5.0 -m "release v0.5.0"
    echo r5 >> skills/pr/SKILL.md; g add -A; g commit -q -m "pr change"
    g checkout -q -b side "$(g rev-parse 'v0.4.0^{commit}')"
    echo side > side.txt; g add -A; g commit -q -m "side"
    g checkout -q main
) || { echo "fixture build failed" >&2; exit 1; }

R1=$(g -C "$REMOTE" rev-parse 'v0.4.0^{commit}')
R2=$(g -C "$REMOTE" rev-parse nightly)
R3=$(g -C "$REMOTE" rev-parse "main~2")
R4=$(g -C "$REMOTE" rev-parse 'v0.5.0^{commit}')
R5=$(g -C "$REMOTE" rev-parse main)
SIDE=$(g -C "$REMOTE" rev-parse side)
export R1 R2 R3 R4 R5 SIDE

(
    cd "$NOTAGS" || exit 1
    g init -q -b main .
    echo x > README.md; g add -A; g commit -q -m "only"
) || { echo "fixture build failed" >&2; exit 1; }
NOTAGS_SHA=$(g -C "$NOTAGS" rev-parse HEAD)

mk_path_without() {
    local dir="$1" skip="$2" t p
    mkdir -p "$dir"
    for t in jq git cat rm mkdir mktemp sort grep head tail sed tr dirname env date wc cut ls uname; do
        [[ "$t" == "$skip" ]] && continue
        p=$(command -v "$t") && [[ -x "$p" ]] && ln -sf "$p" "$dir/$t"
    done
}
NOJQ="$TMPROOT/nojq"; mk_path_without "$NOJQ" jq
NOGIT="$TMPROOT/nogit"; mk_path_without "$NOGIT" git

echo "update-status.sh: remote probe"
reset_home; run_status
assert_eq "exit 0"            "0" "$RC"
assert_eq "valid json"        "object" "$(q 'type')"
assert_eq "repo"              "scuba10steve/skills" "$(q '.repo')"
assert_eq "remote ok"         "ok" "$(q '.remote.status')"
assert_eq "latest tag"        "v0.5.0" "$(q '.remote.latest_tag')"
assert_eq "tag peeled"        "$R4" "$(q '.remote.latest_tag_sha')"
assert_eq "default branch"    "main" "$(q '.remote.default_branch')"
assert_eq "default sha"       "$R5" "$(q '.remote.default_sha')"
assert_eq "no installs"       "0" "$(q '.installs | length')"
assert_eq "not inspected"     "cursor,kiro,project-level skills lock files" "$(q '[.not_inspected[].what] | join(",")')"
assert_eq "no errors"         "0" "$(q '.errors | length')"
g -C "$REMOTE" tag v0.10.0 "$R3"; g -C "$REMOTE" tag v0.9.0 "$R2"
run_status; assert_eq "numeric tag order" "v0.10.0" "$(q '.remote.latest_tag')"
g -C "$REMOTE" tag -d v0.10.0 v0.9.0 >/dev/null

UPDATE_REMOTE="$NOTAGS" run_status_raw
assert_eq "no tags status"    "ok" "$(q '.remote.status')"
assert_eq "no tags latest"    "null,null" "$(q '[.remote.latest_tag,.remote.latest_tag_sha] | map(tostring) | join(",")')"
assert_eq "no tags default"   "$NOTAGS_SHA" "$(q '.remote.default_sha')"

UPDATE_REMOTE="$TMPROOT/nope" run_status_raw
assert_eq "unreachable exit"  "0" "$RC"
assert_eq "unreachable"       "unreachable" "$(q '.remote.status')"
assert_eq "unreachable nulls" "null,null,null,null" "$(q '[.remote.latest_tag,.remote.latest_tag_sha,.remote.default_branch,.remote.default_sha] | map(tostring) | join(",")')"
assert_eq "unreachable error" "1" "$(q '.errors | length')"
assert_eq "bad flag"          "1" "$(bash "$SCRIPT" --nope >/dev/null 2>&1; echo $?)"
assert_eq "bad harness"       "1" "$(bash "$SCRIPT" --harness emacs >/dev/null 2>&1; echo $?)"
assert_eq "good harness"      "0" "$(UPDATE_REMOTE="$REMOTE" bash "$SCRIPT" --harness opencode >/dev/null 2>&1; echo $?)"
assert_eq "help"              "0" "$(bash "$SCRIPT" --help >/dev/null 2>&1; echo $?)"
assert_eq "no jq"             "2" "$(PATH="$NOJQ" /bin/bash "$SCRIPT" >/dev/null 2>&1; echo $?)"
assert_eq "no git"            "2" "$(PATH="$NOGIT" /bin/bash "$SCRIPT" >/dev/null 2>&1; echo $?)"
run_status
assert_eq "scratch removed"   "0" "$(ls -A "$TMPDIR" | wc -l | tr -d ' ')"
UPDATE_REMOTE="$TMPROOT/nope" run_status_raw
assert_eq "scratch removed on failure" "0" "$(ls -A "$TMPDIR" | wc -l | tr -d ' ')"

printf '\nTotal: %d pass, %d fail\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
