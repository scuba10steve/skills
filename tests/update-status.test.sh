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
    OUT=$("$BASH" "$SCRIPT" "$@" 2>/dev/null); RC=$?
    printf '%s' "$OUT" | jq -r '.installs[]? | select(.harness == "skills") | .update_commands[]' >> "$TMPROOT/folder-cmds.txt" 2>/dev/null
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
    write_manifest 0.5.0; g add -A; g commit -q -m "manifest"
) || { echo "fixture build failed" >&2; exit 1; }
NOTAGS_SHA=$(g -C "$NOTAGS" rev-parse HEAD)
NOTAGS_FIRST=$(g -C "$NOTAGS" rev-parse HEAD~1)

CAP="$TMPROOT/fixtures/cap"
mkdir -p "$CAP"
(
    cd "$CAP" || exit 1
    g init -q -b main .
    write_manifest 0.4.0; g add -A; g commit -q -m "base"
    CAP_BASE=$(g rev-parse HEAD)
    echo "$CAP_BASE" > "$TMPROOT/cap-base"
    for i in $(seq 1 60); do echo "$i" > n.txt; g add -A; g commit -q -m "c$i"; done
) || { echo "fixture build failed" >&2; exit 1; }
CAP_BASE=$(cat "$TMPROOT/cap-base")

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
assert_eq "bad flag"          "1" "$("$BASH" "$SCRIPT" --nope >/dev/null 2>&1; echo $?)"
assert_eq "bad harness"       "1" "$("$BASH" "$SCRIPT" --harness emacs >/dev/null 2>&1; echo $?)"
assert_eq "good harness"      "0" "$(UPDATE_REMOTE="$REMOTE" "$BASH" "$SCRIPT" --harness opencode >/dev/null 2>&1; echo $?)"
assert_eq "help"              "0" "$("$BASH" "$SCRIPT" --help >/dev/null 2>&1; echo $?)"
assert_eq "no jq"             "2" "$(PATH="$NOJQ" /bin/bash "$SCRIPT" >/dev/null 2>&1; echo $?)"
assert_eq "no git"            "2" "$(PATH="$NOGIT" /bin/bash "$SCRIPT" >/dev/null 2>&1; echo $?)"
run_status
assert_eq "scratch removed"   "0" "$(ls -A "$TMPDIR" | wc -l | tr -d ' ')"
UPDATE_REMOTE="$TMPROOT/nope" run_status_raw
assert_eq "scratch removed on failure" "0" "$(ls -A "$TMPDIR" | wc -l | tr -d ' ')"

FIX="$SCRIPT_DIR/fixtures/update"

put_claude() {
    local scope="$1" version="$2" rev="$3" ref="${4:-}" src="${5:-$REMOTE}" d="$HOME/.claude/plugins" key="skills@scuba10steve"
    mkdir -p "$d"
    [[ -f "$d/installed_plugins.json" ]] || jq --arg k "$key" '.plugins[$k] = []' "$FIX/claude-installed_plugins.json" > "$d/installed_plugins.json"
    jq --arg k "$key" --arg s "$scope" --arg v "$version" --arg r "$rev" --slurpfile t "$FIX/claude-installed_plugins.json" '
        .plugins[$k] += [$t[0].plugins[$k][0] | .scope = $s | .version = $v | .gitCommitSha = (if $r == "null" then null else $r end)]' \
        "$d/installed_plugins.json" > "$d/tmp.json" && mv "$d/tmp.json" "$d/installed_plugins.json"
    if [[ -z "${PUT_NO_MARKETPLACE:-}" ]]; then
        jq --arg ref "$ref" --arg src "$src" --arg kind "${PUT_SOURCE_KIND:-url}" '
            .scuba10steve.source |= (if $kind == "path" then {source: "directory", path: $src}
                                     else .url = $src end)
            | if $ref != "" then .scuba10steve.source.ref = $ref else . end' \
            "$FIX/claude-known_marketplaces.json" > "$d/known_marketplaces.json"
    fi
}

row() { printf '%s' "$OUT" | jq -c "[.installs[] | select($1)][0]"; }
rj() { printf '%s' "$OUT" | jq -r ".installs[0] | [$1] | map(tostring) | join(\",\")"; }
claude_case() {
    local label="$1"; shift
    reset_home
    put_claude "$@"
    run_status --harness claude
    assert_eq "$label: one row" "1" "$(q '.installs | length')"
    assert_eq "$label: identity" "claude,plugin,version,true" "$(rj '.harness,.method,.gate,.caller')"
}
err_names_file() { q '[(.errors | length), (.errors[0].text | contains("installed_plugins.json"))] | map(tostring) | join(",")'; }

echo "update-status.sh: Claude Code reader and classifier"
claude_case "unpinned behind, version changed" user 0.4.0 "$R1"
assert_eq "ub: tracking and target" "default-branch,default-branch,$R5,0.5.0" "$(rj '.tracking,.target,.target_sha,.target_version')"
assert_eq "ub: state" "behind,true,commits,4,null" "$(rj '.state,.will_update,.preview,.commit_count,.manual')"
assert_eq "ub: first commit sha" "${R2:0:7}" "$(q '.installs[0].commits[0].sha')"
assert_eq "ub: every sha is 7 clean hex" "true" "$(q '.installs[0].commits | all(.sha | test("^[0-9a-f]{7}$"))')"
assert_eq "ub: shas are R2..R5 in order" "${R2:0:7},${R3:0:7},${R4:0:7},${R5:0:7}" "$(q '.installs[0].commits | map(.sha) | join(",")')"
EXPECT_SUBJECT=$(printf 'docs: "quoted" \\ back\ttab \303\274n\303\257')
assert_eq "ub: subject byte for byte" "$EXPECT_SUBJECT" "$(q '.installs[0].commits[0].subject')"
assert_eq "ub: commit list" "4" "$(q '.installs[0].commits | length')"
assert_eq "ub: every commit has a subject" "0" "$(q '[.installs[0].commits[] | select((.subject // "") == "")] | length')"
assert_eq "ub: last subject" "$(g -C "$REMOTE" log -1 --format=%s "$R5")" "$(q '.installs[0].commits[-1].subject')"
assert_eq "ub: commands" '["claude plugin marketplace update scuba10steve","claude plugin update skills@scuba10steve --scope user"]' "$(q '.installs[0].update_commands' | jq -c .)"
assert_eq "ub: all keys present" "true" "$(q '.installs[0] | (["harness","method","scopes","caller","version","revision","tracking","ref","gate","target","target_sha","target_version","state","will_update","preview","commit_count","commits","update_commands","manual","notes"] - keys) == []')"
assert_eq "ub: scopes, version, revision, ref" "[\"user\"],0.4.0,$R1,null" "$(rj '(.scopes|tojson),.version,.revision,.ref')"
UPDATE_REMOTE="$REMOTE" run_status_raw --harness codex
assert_eq "ub: not caller for codex" "false" "$(q '.installs[0].caller')"
UPDATE_REMOTE="$REMOTE" run_status_raw
assert_eq "ub: no harness, not caller" "false" "$(q '.installs[0].caller')"

claude_case "behind, version unchanged" user 0.5.0 "$R4"
assert_eq "bu: fields" "behind,false,1,[]" "$(rj '.state,.will_update,.commit_count,(.update_commands|tojson)')"
assert_eq "bu: note" "waits for a version bump" "$(q '.installs[0].notes | join("|")')"

claude_case "current" user 0.5.0 "$R5"
assert_eq "cur: fields" "current,false,[],0" "$(rj '.state,.will_update,(.commits|tojson),.commit_count')"

claude_case "ahead with differing version" user 0.4.0 "$R5" v0.4.0
assert_eq "ahead: fields" "pinned,latest-tag,$R4,ahead,false,[]" "$(rj '.tracking,.target,.target_sha,.state,.will_update,(.update_commands|tojson)')"

claude_case "pinned behind" user 0.4.0 "$R1" v0.4.0
assert_eq "pb: fields" "pinned,v0.4.0,behind,3,false,[]" "$(rj '.tracking,.ref,.state,.commit_count,.will_update,(.update_commands|tojson)')"
assert_eq "pb: manual names latest tag" "true" "$(q '.installs[0].manual | (startswith("To move to v0.5.0, run: ") and (contains("not exercised") | not))')"

claude_case "diverged" user 0.4.0 "$SIDE"
assert_eq "div: fields" "diverged,false,[]" "$(rj '.state,.will_update,(.commits|tojson)')"
assert_eq "div: has note" "1" "$(q '.installs[0].notes | length')"

ZEROS=0000000000000000000000000000000000000000
claude_case "revision absent from remote" user 0.4.0 "$ZEROS"
assert_eq "abs: fields" "unknown,false,[],0,$R5" "$(rj '.state,.will_update,(.commits|tojson),.commit_count,.target_sha')"
assert_eq "abs: one note" "1" "$(q '.installs[0].notes | length')"

claude_case "no revision in the record" user 0.4.0 null
assert_eq "norev: fields" "null,unknown,[],$R5,0.5.0,true,version-only" "$(rj '.revision,.state,(.commits|tojson),.target_sha,.target_version,.will_update,.preview')"
assert_eq "norev: note" "revision not recorded" "$(q '.installs[0].notes | join("|")')"
assert_eq "norev: commands" "2" "$(q '.installs[0].update_commands | length')"

reset_home
put_claude user 0.4.0 "$NOTAGS_FIRST" "" "$NOTAGS"
UPDATE_REMOTE="$NOTAGS" run_status_raw --harness claude
assert_eq "notags: head version differs so the version rule gives true" "default-branch,behind,true" "$(rj '.tracking,.state,.will_update')"
reset_home
put_claude user 0.4.0 "$NOTAGS_FIRST" v0.4.0 "$NOTAGS"
UPDATE_REMOTE="$NOTAGS" run_status_raw --harness claude
assert_eq "notags with ref: other" "other,unknown,false" "$(rj '.tracking,.state,.will_update')"

reset_home
mkdir -p "$HOME/.claude/plugins"
printf '{"version":2}\n' > "$HOME/.claude/plugins/installed_plugins.json"
run_status --harness claude
assert_eq "no plugins key: no rows" "0" "$(q '.installs | length')"
assert_eq "no plugins key: one error naming file" "1,true" "$(err_names_file)"
printf '{"version":2,"plugins":{"skills@scuba10steve":[{"scope":"user"}]}}\n' > "$HOME/.claude/plugins/installed_plugins.json"
run_status --harness claude
assert_eq "entry without version: no rows" "0" "$(q '.installs | length')"
assert_eq "entry without version: one error naming file" "1,true" "$(err_names_file)"
printf '{not json' > "$HOME/.claude/plugins/installed_plugins.json"
run_status --harness claude
assert_eq "malformed: no rows" "0" "$(q '.installs | length')"
assert_eq "malformed: one error naming file" "1,true" "$(err_names_file)"
printf '{"version":2,"plugins":{"skills@scuba10steve":[]}}\n' > "$HOME/.claude/plugins/installed_plugins.json"
run_status --harness claude
assert_eq "empty entry: no rows, no errors" "0,0" "$(q '[(.installs | length), (.errors | length)] | map(tostring) | join(",")')"

claude_case "ref is a branch" user 0.4.0 "$R1" main
assert_eq "branch: fields" "other,null,null,null,unknown,[]" "$(rj '.tracking,.target,.target_sha,.target_version,.state,(.update_commands|tojson)')"
claude_case "ref is a SHA" user 0.4.0 "$R1" "$R2"
assert_eq "sha ref: tracking" "other,false" "$(rj '.tracking,.will_update')"
claude_case "ref is an unknown tag" user 0.4.0 "$R1" v9.9.9
assert_eq "unknown tag: tracking" "other,unknown" "$(rj '.tracking,.state')"

claude_case "fork source" user 0.4.0 "$R1" "" "https://github.com/someone/skills-fork.git"
assert_eq "fork: tracking and note" "other,true" "$(rj '.tracking,(.notes | join("|") | contains("someone/skills-fork"))')"
reset_home
PUT_SOURCE_KIND=path put_claude user 0.4.0 "$R1" "" /tmp/pack
run_status --harness claude
assert_eq "directory source: tracking and note" "other,true" "$(rj '.tracking,(.notes | join("|") | contains("/tmp/pack"))')"
reset_home
PUT_NO_MARKETPLACE=1 put_claude user 0.4.0 "$R1"
run_status --harness claude
assert_eq "no marketplace: tracking and note" "other,no marketplace record" "$(rj '.tracking,(.notes | join("|"))')"

reset_home
put_claude user 0.4.0 "$R1"
put_claude project 0.4.0 "$R1"
run_status --harness claude
assert_eq "two scopes: rows" "2" "$(q '.installs | length')"
assert_eq "two scopes: scopes" '["user"],["project"]' "$(q '.installs | map(.scopes | tojson) | join(",")')"
assert_eq "user row" "true,2" "$(q '.installs[0] | [.will_update, (.update_commands | length)] | map(tostring) | join(",")')"
assert_eq "project row" "false,0,scope not updated by this skill" "$(q '.installs[1] | [.will_update, (.update_commands | length), (.notes | join("|"))] | map(tostring) | join(",")')"

reset_home
put_claude user 0.4.0 "$CAP_BASE" "" "$CAP"
UPDATE_REMOTE="$CAP" run_status_raw --harness claude
assert_eq "cap: list capped, count true" "50,60,behind" "$(rj '(.commits|length),.commit_count,.state')"
assert_eq "cap: every sha is 7 clean hex" "true" "$(q '.installs[0].commits | all(.sha | test("^[0-9a-f]{7}$"))')"
assert_eq "cap: oldest first" "c1,c50" "$(q '[.installs[0].commits[0].subject, .installs[0].commits[49].subject] | join(",")')"

reset_home
put_claude user 0.4.0 "$R1"
UPDATE_REMOTE="$TMPROOT/nope" run_status_raw --harness claude
assert_eq "unreachable remote: row" "unknown,false,null,null,[]" "$(rj '.state,.will_update,.target_sha,.target_version,(.update_commands|tojson)')"

reset_home
put_claude user 0.4.0 "$R1"
BEFORE=$(find "$HOME" -type f -exec cksum {} + | sort | cksum)
run_status --harness claude
assert_eq "home unchanged" "$BEFORE" "$(find "$HOME" -type f -exec cksum {} + | sort | cksum)"

put_duo() {
    local scopes="$1" version="$2" rev="$3" ref="${4:-}" src="${5:-$REMOTE}" d="$HOME/.gitlab/duo" key="skills@scuba10steve" sc
    mkdir -p "$d"
    jq --arg k "$key" '.plugins[$k] = []' "$FIX/duo-installed_plugins.json" > "$d/installed_plugins.json"
    for sc in $(printf '%s' "$scopes" | tr ',' ' '); do
        jq --arg k "$key" --arg s "$sc" --arg v "$version" --arg r "$rev" --slurpfile t "$FIX/duo-installed_plugins.json" '
            .plugins[$k] += [$t[0].plugins[$k][0] | .scope = $s | .version = $v | .installedRevision = (if $r == "null" then null else $r end)]' \
            "$d/installed_plugins.json" > "$d/tmp.json" && mv "$d/tmp.json" "$d/installed_plugins.json"
    done
    if [[ -z "${PUT_NO_MARKETPLACE:-}" ]]; then
        jq --arg ref "$ref" --arg src "$src" '
            .scuba10steve.source.url = $src
            | if $ref != "" then .scuba10steve.source.ref = $ref else . end' \
            "$FIX/duo-known_marketplaces.json" > "$d/known_marketplaces.json"
    fi
}
duo_case() {
    local label="$1"; shift
    reset_home
    put_duo "$@"
    run_status --harness duo
    assert_eq "$label: one row" "1" "$(q '.installs | length')"
    assert_eq "$label: identity" "duo,plugin,version,true" "$(rj '.harness,.method,.gate,.caller')"
}
duo_err_names_file() { q '[(.errors | length), (.errors[0].text | contains("installed_plugins.json"))] | map(tostring) | join(",")'; }

echo "update-status.sh: Duo reader"
duo_case "duo unpinned behind" user 0.4.0 "$R1"
assert_eq "duo ub: fields" "default-branch,behind,true,commits,[\"user\"],false" "$(rj '.tracking,.state,.will_update,.preview,(.scopes|tojson),(.mixed // false)')"
assert_eq "duo ub: commands" '["duo plugin marketplace update scuba10steve","duo plugin update skills@scuba10steve"]' "$(q '.installs[0].update_commands' | jq -c .)"

duo_case "duo two scopes" user,project 0.4.0 "$R1"
assert_eq "duo scopes: fields" '["user","project"],true,false' "$(rj '(.scopes|tojson),.will_update,(.mixed // false)')"

duo_case "duo no revision, version differs" user 0.4.0 null
assert_eq "duo norev: fields" "null,unknown,true,version-only,[],0.5.0" "$(rj '.revision,.state,.will_update,.preview,(.commits|tojson),.target_version')"
assert_eq "duo norev: note" "revision not recorded" "$(q '.installs[0].notes | join("|")')"

duo_case "duo no revision, version equal" user 0.5.0 null
assert_eq "duo norev equal: fields" "unknown,false,none" "$(rj '.state,.will_update,.preview')"

duo_case "duo pinned" user 0.4.0 "$R1" v0.4.0
assert_eq "duo pinned: fields" "pinned,false" "$(rj '.tracking,.will_update')"

duo_add_project_scope() {
    jq --arg v "$1" --arg r "$2" '.plugins["skills@scuba10steve"] += [(.plugins["skills@scuba10steve"][0] | .scope = "project" | .version = $v | .installedRevision = $r)]' \
        "$HOME/.gitlab/duo/installed_plugins.json" > "$HOME/.gitlab/duo/tmp.json" && mv "$HOME/.gitlab/duo/tmp.json" "$HOME/.gitlab/duo/installed_plugins.json"
}
reset_home
put_duo user 0.4.0 "$R1"
duo_add_project_scope 0.5.0 "$R4"
run_status --harness duo
assert_eq "duo disagree: one row, lowest version" "1,0.4.0,$R1,true" "$(q '[(.installs | length), .installs[0].version, .installs[0].revision, .installs[0].mixed] | map(tostring) | join(",")')"
reset_home
put_duo user 0.9.0 "$R1"
duo_add_project_scope 0.10.0 "$R4"
run_status --harness duo
assert_eq "duo disagree: 0.9.0 is lower than 0.10.0" "0.9.0,true" "$(rj '.version,.mixed')"

UNREAD="$TMPROOT/fixtures/unreadable"
mkdir -p "$UNREAD"
(
    cd "$UNREAD" || exit 1
    g init -q -b main .
    write_manifest 0.4.0; g add -A; g commit -q -m "base"
    g rev-parse HEAD > "$TMPROOT/unread-base"
    g rm -q plugin.json; g commit -q -m "drop manifest"
) || { echo "fixture build failed" >&2; exit 1; }
reset_home
put_duo user 0.4.0 "$(cat "$TMPROOT/unread-base")" "" "$UNREAD"
UPDATE_REMOTE="$UNREAD" run_status_raw --harness duo
assert_eq "duo unreadable manifest: fields" "null,behind,false,1" "$(rj '.target_version,.state,.will_update,(.notes | length)')"

reset_home
PUT_NO_MARKETPLACE=1 put_duo user 0.4.0 "$R1"
run_status --harness duo
assert_eq "duo no marketplace: tracking and note" "other,no marketplace record" "$(rj '.tracking,(.notes | join("|"))')"
printf '{"plugins":{"skills@scuba10steve":[]}}\n' > "$HOME/.gitlab/duo/installed_plugins.json"
run_status --harness duo
assert_eq "duo empty entry: no rows, no errors" "0,0" "$(q '[(.installs | length), (.errors | length)] | map(tostring) | join(",")')"
printf '{not json' > "$HOME/.gitlab/duo/installed_plugins.json"
run_status --harness duo
assert_eq "duo malformed: no rows" "0" "$(q '.installs | length')"
assert_eq "duo malformed: one error naming file" "1,true" "$(duo_err_names_file)"

clone_at() {
    local dest="$1" sha="$2"
    mkdir -p "$(dirname "$dest")"
    g clone -q "$REMOTE" "$dest" && g -C "$dest" checkout -q --detach "$sha"
}

put_codex() {
    local version="$1" sha="$2" ref="${3:-}" d="$HOME/.codex"
    mkdir -p "$d"
    clone_at "$d/plugins/cache/scuba10steve/skills/$version" "$sha"
    sed "s|SOURCE|$REMOTE|" "$FIX/codex-config.toml" > "$d/config.toml"
    if [[ -n "$ref" ]]; then
        sed "s|^source = .*|&\\
ref = \"$ref\"|" "$d/config.toml" > "$d/tmp.toml" && mv "$d/tmp.toml" "$d/config.toml"
    fi
}

put_gemini() {
    local sha="$1" ref="${2:-}" d="$HOME/.gemini/extensions/skills"
    clone_at "$d" "$sha"
    jq --arg s "$REMOTE" --arg r "$ref" '.source = $s | if $r != "" then .ref = $r else . end' \
        "$FIX/gemini-extension-install.json" > "$d/.gemini-extension-install.json"
}

sum_tree() { find "$1" -type f -exec cksum {} + | sort | cksum; ls -laR "$1" | cksum; }
codex_dir() { printf '%s' "$HOME/.codex/plugins/cache/scuba10steve/skills"; }
gemini_dir() { printf '%s' "$HOME/.gemini/extensions/skills"; }

echo "update-status.sh: Codex and Gemini readers"
reset_home
put_codex 0.4.0 "$R4"
BEFORE_C=$(sum_tree "$(codex_dir)")
run_status --harness codex
assert_eq "codex ub: one row" "1" "$(q '.installs | length')"
assert_eq "codex ub: identity" "codex,plugin,commit,true" "$(rj '.harness,.method,.gate,.caller')"
assert_eq "codex ub: fields" "default-branch,0.4.0,$R4,behind,true,1" "$(rj '.tracking,.version,.revision,.state,.will_update,.commit_count')"
assert_eq "codex ub: commands" '["codex plugin marketplace upgrade scuba10steve"]' "$(q '.installs[0].update_commands' | jq -c .)"
assert_eq "codex ub: checkout untouched" "$BEFORE_C" "$(sum_tree "$(codex_dir)")"

reset_home
put_codex 0.4.0 "$R1" v0.4.0
BEFORE_C=$(sum_tree "$(codex_dir)")
run_status --harness codex
assert_eq "codex pinned: fields" "pinned,v0.4.0,false,[]" "$(rj '.tracking,.ref,.will_update,(.update_commands|tojson)')"
assert_eq "codex pinned: checkout untouched" "$BEFORE_C" "$(sum_tree "$(codex_dir)")"

reset_home
put_codex 0.5.0 "$R5"
BEFORE_C=$(sum_tree "$(codex_dir)")
run_status --harness codex
assert_eq "codex current: fields" "current,false,[]" "$(rj '.state,.will_update,(.update_commands|tojson)')"
assert_eq "codex current: checkout untouched" "$BEFORE_C" "$(sum_tree "$(codex_dir)")"

reset_home
put_codex 0.5.0 "$R5"
{ printf '[marketplaces.other]\nsource = "x"\nref = "x"\n\n'; cat "$HOME/.codex/config.toml"; printf '\n[plugins.later]\nref = "y"\n'; } > "$HOME/.codex/tmp.toml"
mv "$HOME/.codex/tmp.toml" "$HOME/.codex/config.toml"
run_status --harness codex
assert_eq "codex other and later tables' ref ignored" "default-branch,null" "$(rj '.tracking,.ref')"

reset_home
put_codex 0.5.0 "$R5"
printf '[marketplaces.scuba10steve]\nsource_type = "git"\nsource   =   "%s"\n' "$REMOTE" > "$HOME/.codex/config.toml"
run_status --harness codex
assert_eq "codex spaces around =" "default-branch,current" "$(rj '.tracking,.state')"

reset_home
put_codex 0.5.0 "$R5"
printf 'model = "x"\n' > "$HOME/.codex/config.toml"
run_status --harness codex
assert_eq "codex no table" "other,no marketplace record" "$(rj '.tracking,(.notes | join("|"))')"
rm -f "$HOME/.codex/config.toml"
run_status --harness codex
assert_eq "codex no config file" "1,other,0" "$(q '[(.installs | length), .installs[0].tracking, (.errors | length)] | map(tostring) | join(",")')"

reset_home
put_codex 0.9.0 "$R1"
clone_at "$HOME/.codex/plugins/cache/scuba10steve/skills/0.10.0" "$R5"
run_status --harness codex
assert_eq "codex highest version dir" "1,0.10.0,$R5" "$(q '[(.installs | length), .installs[0].version, .installs[0].revision] | map(tostring) | join(",")')"

reset_home
put_codex 0.4.0 "$R1"
rm -rf "$(codex_dir)/0.4.0/.git"
run_status --harness codex
assert_eq "codex checkout without HEAD" "null,unknown,false,0" "$(rj '.revision,.state,.will_update,(.errors|length)')"

reset_home
mkdir -p "$(codex_dir)"
run_status --harness codex
assert_eq "codex cache without version dir: no row, no error" "0,0" "$(q '[(.installs | length), (.errors | length)] | map(tostring) | join(",")')"

reset_home
put_gemini "$R1"
printf '{"name":"skills","version":"%s"}\n' "$(g -C "$(gemini_dir)" show HEAD:plugin.json | jq -r .version)" > "$(gemini_dir)/gemini-extension.json"
BEFORE_G=$(sum_tree "$(gemini_dir)")
run_status --harness gemini
assert_eq "gemini ub: one row" "1" "$(q '.installs | length')"
assert_eq "gemini ub: identity" "gemini,extension,commit,true" "$(rj '.harness,.method,.gate,.caller')"
assert_eq "gemini ub: fields" "default-branch,behind,true,0.4.0,$R1" "$(rj '.tracking,.state,.will_update,.version,.revision')"
assert_eq "gemini command" 'echo y | gemini extensions update skills' "$(q '.installs[] | select(.harness=="gemini") | .update_commands[0]')"
assert_eq "gemini one command" "1" "$(q '.installs[] | select(.harness=="gemini") | .update_commands | length')"
assert_eq "gemini ub: checkout untouched" "$BEFORE_G" "$(sum_tree "$(gemini_dir)")"

reset_home
put_gemini "$R1"
run_status --harness gemini
assert_eq "gemini no gemini-extension.json: version null" "null,behind" "$(rj '.version,.state')"

reset_home
put_gemini "$R1" v0.4.0
BEFORE_G=$(sum_tree "$(gemini_dir)")
run_status --harness gemini
assert_eq "gemini pinned: fields" "pinned,v0.4.0,false,[]" "$(rj '.tracking,.ref,.will_update,(.update_commands|tojson)')"
assert_eq "gemini pinned: checkout untouched" "$BEFORE_G" "$(sum_tree "$(gemini_dir)")"

reset_home
put_gemini "$R1"
printf '{not json' > "$(gemini_dir)/.gemini-extension-install.json"
run_status --harness gemini
assert_eq "gemini malformed: no row, one error naming file" "0,1,true" "$(q '[(.installs | length), (.errors | length), (.errors[0].text | contains(".gemini-extension-install.json"))] | map(tostring) | join(",")')"

reset_home
put_codex 0.4.0 "$R4"
put_gemini "$R1"
BEFORE_C=$(sum_tree "$(codex_dir)"); BEFORE_G=$(sum_tree "$(gemini_dir)")
run_status --harness gemini
assert_eq "caller gemini" "true,false" "$(q '[(.installs[] | select(.harness=="gemini") | .caller), (.installs[] | select(.harness=="codex") | .caller)] | map(tostring) | join(",")')"
assert_eq "both: checkouts untouched" "$BEFORE_C,$BEFORE_G" "$(sum_tree "$(codex_dir)"),$(sum_tree "$(gemini_dir)")"

put_lock() {
    local arg name rest sha ref src d="$HOME/.agents" entries="[]"
    mkdir -p "$d"
    for arg in "$@"; do
        name="${arg%%=*}"; rest="${arg#*=}"
        IFS=: read -r sha ref src <<< "$rest"
        src="${src:-scuba10steve/skills}"
        entries=$(jq -c --arg n "$name" --arg c "$sha" --arg r "$ref" --arg s "$src" --slurpfile t "$FIX/skill-lock.json" '
            . + [$t[0].skills.rfr | .commit = $c | .skillPath = "skills/\($n)/SKILL.md" | .source = $s
                 | .sourceUrl = (if $s == "scuba10steve/skills" then .sourceUrl else "https://github.com/\($s).git" end)
                 | if $r != "" then .ref = $r else . end | {key: $n, value: .}]' <<< "$entries")
    done
    jq --argjson e "$entries" '.skills = ($e | from_entries)' "$FIX/skill-lock.json" > "$d/.skill-lock.json"
}
ZEROS=0000000000000000000000000000000000000000
fr() { printf '%s' "$OUT" | jq -r ".installs[0] | [$1] | map(tostring) | join(\",\")"; }
frn() { local n="$1"; printf '%s' "$OUT" | jq -r ".installs[$n] | [$2] | map(tostring) | join(\",\")"; }
pending_names() { q '.installs[0].skills | map(select(.pending) | .name) | join(",")'; }

echo "update-status.sh: skills lock folder row"
reset_home; put_lock "rfr=$R5" "pr=$R5"
run_status --harness opencode
assert_eq "folder all current: identity" "1,skills,folder,folder,true,[\"user\"],null" "$(q '.installs | length'),$(fr '.harness,.method,.gate,.caller,(.scopes|tojson),.version')"
assert_eq "folder all current: fields" "current,false,[],true,false" "$(fr '.state,.will_update,(.commits|tojson),(.skills|length == 2),.mixed')"
assert_eq "folder all current: none pending" "" "$(pending_names)"
assert_eq "folder all current: tracking" "default-branch,default-branch,$R5,null,$R5" "$(fr '.tracking,.target,.target_sha,.ref,.revision')"

reset_home; put_lock "rfr=$R3" "pr=$R5"
run_status --harness opencode
assert_eq "folder mixed nothing pending" "current,false,[],true,$R3" "$(fr '.state,.will_update,(.commits|tojson),.mixed,.revision')"
assert_eq "folder mixed: none pending" "" "$(pending_names)"

reset_home; put_lock "rfr=$R1" "pr=$R5"
run_status --harness opencode
assert_eq "folder one pending: names" "rfr" "$(pending_names)"
assert_eq "folder one pending: fields" "behind,true,commits,1,[\"npx skills update -g -y rfr\"]" "$(fr '.state,.will_update,.preview,.commit_count,(.update_commands|tojson)')"
assert_eq "folder one pending: commits" "${R3:0:7}" "$(q '.installs[0].commits | map(.sha) | join(",")')"
assert_eq "folder one pending: no unverified note" "0" "$(q '.installs[0].notes | map(select(contains("not yet verified"))) | length')"
assert_eq "folder one pending: skill shape" "rfr,$R1,true" "$(q '.installs[0].skills[] | select(.name=="rfr") | [.name,.commit,.pending] | map(tostring) | join(",")')"
assert_eq "folder one pending: skill keys" "commit,name,pending" "$(q '.installs[0].skills[0] | keys | join(",")')"

reset_home; put_lock "rfr=$R1" "pr=$R1"
run_status --harness opencode
assert_eq "folder both pending: commits" "${R3:0:7},${R5:0:7}" "$(q '.installs[0].commits | map(.sha) | join(",")')"
assert_eq "folder both pending: command" '["npx skills update -g -y pr rfr"]' "$(q '.installs[0].update_commands | tojson')"
assert_eq "folder both pending: count" "2,true" "$(fr '.commit_count,.will_update')"
assert_eq "folder no command is the unnamed form" "0" "$(q '[.installs[].update_commands[] | select(endswith("-y"))] | length')"

reset_home; put_lock "rfr=$R1:v0.4.0" "pr=$R1:v0.4.0"
run_status --harness opencode
assert_eq "folder pinned: tracking" "pinned,$R4,v0.4.0" "$(fr '.tracking,.target_sha,.ref')"
assert_eq "folder pinned: pending" "rfr" "$(pending_names)"
assert_eq "folder pinned: no update, manual set" "false,[],true,behind" "$(fr '.will_update,(.update_commands|tojson),(.manual != null),.state')"

reset_home; put_lock "rfr=$R1:v0.4.0" "pr=$R1"
run_status --harness opencode
assert_eq "folder ref groups: two rows" "2,true,true" "$(q '.installs | length'),$(frn 0 '.caller'),$(frn 1 '.caller')"
assert_eq "folder ref groups: no-ref row" "default-branch,pr,null,pr,true,[\"npx skills update -g -y pr\"]" "$(frn 0 '.tracking,(.skills|map(.name)|join(",")),.ref,(.skills|map(select(.pending)|.name)|join(",")),.will_update,(.update_commands|tojson)')"
assert_eq "folder ref groups: tag row" "pinned,rfr,v0.4.0,rfr,false,[],behind" "$(frn 1 '.tracking,(.skills|map(.name)|join(",")),.ref,(.skills|map(select(.pending)|.name)|join(",")),.will_update,(.update_commands|tojson),.state')"
assert_eq "folder ref groups: tag row target" "$R4" "$(frn 1 '.target_sha')"
assert_eq "folder ref groups: tag row manual names its skills" "To move to v0.5.0, run: npx skills add https://github.com/scuba10steve/skills.git#v0.5.0 -g -a <agent…> -s rfr If a step fails, re-run the install form from https://github.com/scuba10steve/skills#install." "$(frn 1 '.manual')"
assert_eq "folder ref groups: no-ref row has no manual" "null" "$(frn 0 '.manual')"

reset_home; put_lock "rfr=$R1" "pr=$R1:feat/x"
run_status --harness opencode
assert_eq "folder branch ref: two rows" "2" "$(q '.installs | length')"
assert_eq "folder branch ref: unpinned row updatable" "default-branch,rfr,true,[\"npx skills update -g -y rfr\"]" "$(frn 0 '.tracking,(.skills|map(.name)|join(",")),.will_update,(.update_commands|tojson)')"
assert_eq "folder branch ref: branch row other, no command" "other,feat/x,false,[],true" "$(frn 1 '.tracking,.ref,.will_update,(.update_commands|tojson),(.notes|join("|")|contains("ref feat/x is not a release tag"))')"

reset_home; put_lock "rfr=$R1:feat/y" "pr=$R1:feat/x" "aa=$R1:feat/x"
run_status --harness opencode
assert_eq "folder ref groups: sorted refs, one row each" "feat/x,feat/y" "$(q '.installs | map(.ref) | join(",")')"

reset_home; put_lock "rfr=$ZEROS"
run_status --harness opencode
assert_eq "folder commit missing" "unknown,false,[],true,null" "$(fr '.state,.will_update,(.commits|tojson),(.notes|join("|")|contains("rfr")),.revision')"

reset_home; put_lock "rfr=$SIDE"
run_status --harness opencode
assert_eq "folder not an ancestor" "unknown,false,[],true" "$(fr '.state,.will_update,(.commits|tojson),(.notes|join("|")|contains("rfr"))')"

reset_home; put_lock "extra=$R1::someone/other"
run_status --harness opencode
assert_eq "folder other source only: no row, no error" "0,0" "$(q '[(.installs | length), (.errors | length)] | map(tostring) | join(",")')"

reset_home; put_lock "rfr=$R1" "extra=$R1::someone/other"
run_status --harness opencode
assert_eq "folder mixed sources" "rfr" "$(q '.installs[0].skills | map(.name) | join(",")')"

reset_home; put_lock "rfr=$R1"
run_status --harness kiro
assert_eq "folder kiro: not caller" "false" "$(fr '.caller')"
run_status
assert_eq "folder no harness: not caller" "false" "$(fr '.caller')"

reset_home; put_lock "rfr=$R1" "my skill=$R5"
run_status --harness opencode
assert_eq "folder unsafe name: no command" "false,[],true" "$(fr '.will_update,(.update_commands|tojson),(.notes|join("|")|contains("my skill"))')"

reset_home; put_lock "rfr=$R5" "-g=$R1"
jq '.skills["-g"].skillPath = "skills/pr/SKILL.md"' "$HOME/.agents/.skill-lock.json" > "$TMPROOT/lock.tmp" && mv "$TMPROOT/lock.tmp" "$HOME/.agents/.skill-lock.json"
run_status --harness opencode
assert_eq "folder unsafe name pending: pending, no command" "-g,false,[],0,true" "$(pending_names),$(fr '.will_update,(.update_commands|tojson)'),$(q '[.installs[].update_commands[]] | length'),$(fr '(.notes|join("|")|contains("-g"))')"

reset_home; put_lock "=$R1"
run_status --harness opencode
assert_eq "folder empty skill name pending: no command, note" "behind,false,[],true" "$(fr '.state,.will_update,(.update_commands|tojson),(.notes|join("|")|contains("no pending skill names"))')"

for bad in -g --yes ..; do
    reset_home; put_lock "rfr=$R1" "$bad=$R5"
    run_status --harness opencode
    assert_eq "folder unsafe name $bad: no command" "false,[],true" "$(fr '.will_update,(.update_commands|tojson),(.notes|join("|")|contains("'"$bad"'"))')"
done

reset_home; put_lock "rfr=$R1"
jq '.skills = {}' "$HOME/.agents/.skill-lock.json" > "$TMPROOT/lock.tmp" && mv "$TMPROOT/lock.tmp" "$HOME/.agents/.skill-lock.json"
run_status --harness opencode
assert_eq "folder empty skills: no row, no error" "0,0" "$(q '[(.installs | length), (.errors | length)] | map(tostring) | join(",")')"

reset_home; mkdir -p "$HOME/.agents"; printf '{"version":3}\n' > "$HOME/.agents/.skill-lock.json"
run_status --harness opencode
assert_eq "folder lock without skills: no row, no error" "0,0" "$(q '[(.installs | length), (.errors | length)] | map(tostring) | join(",")')"

reset_home; mkdir -p "$HOME/.agents"; printf '{not json' > "$HOME/.agents/.skill-lock.json"
run_status --harness opencode
assert_eq "folder malformed: no row, one error naming file" "0,1,true" "$(q '[(.installs | length), (.errors | length), (.errors[0].text | contains(".skill-lock.json"))] | map(tostring) | join(",")')"

reset_home; mkdir -p "$HOME/.agents"; printf '{"skills":[1]}\n' > "$HOME/.agents/.skill-lock.json"
run_status --harness opencode
assert_eq "folder wrong shape: no row, one error" "0,1" "$(q '[(.installs | length), (.errors | length)] | map(tostring) | join(",")')"

echo "update-status.sh: new pack skills"
NS_CMD='["npx skills update -g -y --discover --source scuba10steve/skills"]'
reset_home; put_lock "rfr=$R5"
run_status --harness opencode
assert_eq "new skills only: fields" '["pr"],current,new-skills,true' "$(fr '(.new_skills|tojson),.state,.preview,.will_update')"
assert_eq "new skills only: command" "$NS_CMD" "$(q '.installs[0].update_commands | tojson')"

reset_home; put_lock "rfr=$R1"
run_status --harness opencode
assert_eq "new skills and pending: fields" '["pr"],behind,commits,true' "$(fr '(.new_skills|tojson),.state,.preview,.will_update')"
assert_eq "new skills and pending: command" '["npx skills update -g -y rfr --discover"]' "$(q '.installs[0].update_commands | tojson')"

reset_home; put_lock "rfr=$R5" "pr=$R5"
run_status --harness opencode
assert_eq "no new skills: nothing to do" "[],current,none,false,[]" "$(fr '(.new_skills|tojson),.state,.preview,.will_update,(.update_commands|tojson)')"

reset_home; put_lock "rfr=$R5" "extra=$R1:v0.4.0"
run_status --harness opencode
assert_eq "new skills with second group: no command, note" '2,["pr"],false,[],true' "$(q '.installs | length'),$(frn 0 '(.new_skills|tojson),.will_update,(.update_commands|tojson),(.notes|join("|")|contains("new skills available; add them with npx skills add (see https://github.com/scuba10steve/skills#install)"))')"
assert_eq "new skills with second group: only the first row lists them" "[]" "$(frn 1 '(.new_skills|tojson)')"

reset_home; put_lock "rfr=$R5"
jq '.skills.rfr.source = "scuba10steve/skills extra"' "$HOME/.agents/.skill-lock.json" > "$TMPROOT/lock.tmp" && mv "$TMPROOT/lock.tmp" "$HOME/.agents/.skill-lock.json"
run_status --harness opencode
assert_eq "new skills with unsafe source: no command" '["pr"],false,[],true' "$(fr '(.new_skills|tojson),.will_update,(.update_commands|tojson),(.notes|join("|")|contains("new skills available"))')"

NS_NOTE="new skills available; add them with npx skills add (see https://github.com/scuba10steve/skills#install)"
reset_home; put_lock "rfr=$R5"
jq '.skills.rfr.source = "other/repo"' "$HOME/.agents/.skill-lock.json" > "$TMPROOT/lock.tmp" && mv "$TMPROOT/lock.tmp" "$HOME/.agents/.skill-lock.json"
run_status --harness opencode
assert_eq "new skills with a non-pack source: no command, note" '["pr"],false,[],true' "$(fr '(.new_skills|tojson),.will_update,(.update_commands|tojson),(.notes|index("'"$NS_NOTE"'") != null)')"
for DASHSRC in --yes -x; do
    reset_home; put_lock "rfr=$R5"
    jq --arg s "$DASHSRC" '.skills.rfr.source = $s' "$HOME/.agents/.skill-lock.json" > "$TMPROOT/lock.tmp" && mv "$TMPROOT/lock.tmp" "$HOME/.agents/.skill-lock.json"
    run_status --harness opencode
    assert_eq "new skills with source $DASHSRC: no command, note" '["pr"],false,[],true' "$(fr '(.new_skills|tojson),.will_update,(.update_commands|tojson),(.notes|index("'"$NS_NOTE"'") != null)')"
done
reset_home; put_lock "rfr=$R5" "extra=$R5::https://github.com/scuba10steve/skills"
run_status --harness opencode
assert_eq "new skills with two source spellings: no command, note" '["pr"],false,[],true' "$(fr '(.new_skills|tojson),.will_update,(.update_commands|tojson),(.notes|index("'"$NS_NOTE"'") != null)')"

reset_home; put_lock "rfr=$R1:v0.4.0"
run_status --harness opencode
assert_eq "new skills on a pinned row: no command, manual set" '["pr"],pinned,false,[],true' "$(fr '(.new_skills|tojson),.tracking,.will_update,(.update_commands|tojson),(.manual != null)')"
reset_home; put_lock "rfr=$R4:v0.4.0"
run_status --harness opencode
assert_eq "new skills on a current pinned row: manual still set" '["pr"],current,new-skills,false,[],true' "$(fr '(.new_skills|tojson),.state,.preview,.will_update,(.update_commands|tojson),(.manual != null)')"

reset_home; put_lock "rfr=$R5"
UPDATE_REMOTE="$TMPROOT/nope" run_status_raw --harness opencode
assert_eq "new skills offline: none, no command" '[],false,[]' "$(fr '(.new_skills|tojson),.will_update,(.update_commands|tojson)')"

reset_home; put_claude user 0.4.0 "$R1"
run_status --harness claude
assert_eq "new_skills is a folder row field only" "false" "$(q '[.installs[] | has("new_skills")] | any')"

reset_home; put_lock "rfr=$R1"
BEFORE_L=$(cksum < "$HOME/.agents/.skill-lock.json")
UPDATE_REMOTE="$TMPROOT/nope" run_status_raw --harness opencode
assert_eq "folder remote unreachable" "unknown,false,$R1" "$(fr '.state,.will_update,.revision')"
assert_eq "folder lock untouched" "$BEFORE_L" "$(cksum < "$HOME/.agents/.skill-lock.json")"

reset_home; put_claude user 0.4.0 "$R1"; put_lock "rfr=$R1"
run_status --harness claude
assert_eq "claude and folder side by side" "2,claude:true,skills:false" "$(q '"\(.installs | length),\(.installs | map("\(.harness):\(.caller)") | join(","))"')"

echo "update-status.sh: us_source_is_pack and us_commands"
lib() { ( unset UPDATE_REMOTE; UPDATE_STATUS_LIB=1; . "$SCRIPT"; "$@" ); }
for s in git@github.com:scuba10steve/skills.git https://github.com/scuba10steve/skills https://GitHub.com/Scuba10Steve/skills/ ssh://git@github.com/scuba10steve/skills.git scuba10steve/skills; do
    lib us_source_is_pack "$s"; assert_eq "pack: $s" "0" "$?"
done
for s in https://github.com/scuba10steve/skills-fork /tmp/pack ""; do
    lib us_source_is_pack "$s"; assert_eq "not pack: $s" "1" "$?"
done
( UPDATE_REMOTE=/x/y; UPDATE_STATUS_LIB=1; . "$SCRIPT"; us_source_is_pack /x/y ); assert_eq "pack: UPDATE_REMOTE" "0" "$?"
assert_eq "commands skills with no names" '[]' "$(lib us_commands skills)"
assert_eq "commands skills discover without source" '[]' "$(lib us_commands skills "" --discover)"
assert_eq "commands skills source without discover" '[]' "$(lib us_commands skills "" "" owner/repo)"
assert_eq "commands skills discover with source" '["npx skills update -g -y --discover --source owner/repo"]' "$(lib us_commands skills "" --discover owner/repo)"
assert_eq "commands skills discover with unsafe source" '[]' "$(lib us_commands skills "" --discover "a b")"
assert_eq "commands skills discover with dash-first source" '[]' "$(lib us_commands skills "" --discover --yes)"
assert_eq "commands skills discover with dash source" '[]' "$(lib us_commands skills "" --discover -x)"
assert_eq "commands skills names and discover" '["npx skills update -g -y a b --discover"]' "$(lib us_commands skills "a b" --discover)"
assert_eq "commands skills with names" '["npx skills update -g -y a b"]' "$(lib us_commands skills "a b")"
assert_eq "commands gemini" '["echo y | gemini extensions update skills"]' "$(lib us_commands gemini)"
assert_eq "commands codex" '["codex plugin marketplace upgrade scuba10steve"]' "$(lib us_commands codex)"
assert_eq "commands duo" '["duo plugin marketplace update scuba10steve","duo plugin update skills@scuba10steve"]' "$(lib us_commands duo)"

echo "update-status.sh: re-pin commands in manual"
RP=" If a step fails, re-run the install form from https://github.com/scuba10steve/skills#install."
repin_case() {
    local label="$1" expected="$2"
    assert_eq "$label: manual" "$expected" "$(q '.installs[0].manual')"
    assert_eq "$label: no update" "false,[]" "$(rj '.will_update,(.update_commands|tojson)')"
}
reset_home; put_claude user 0.4.0 "$R1" v0.4.0
run_status --harness claude
repin_case "repin claude" "To move to v0.5.0, run: claude plugin uninstall skills@scuba10steve && claude plugin marketplace remove scuba10steve && claude plugin marketplace add $REMOTE#v0.5.0 && claude plugin install skills@scuba10steve$RP"
reset_home; put_duo user 0.4.0 "$R1" v0.4.0
run_status --harness duo
repin_case "repin duo" "To move to v0.5.0, run: duo plugin uninstall skills@scuba10steve && duo plugin marketplace remove scuba10steve && duo plugin marketplace add $REMOTE#v0.5.0 && duo plugin install skills@scuba10steve$RP"
DUO_REPIN="To move to v0.5.0, run: duo plugin uninstall skills@scuba10steve && duo plugin marketplace remove scuba10steve && duo plugin marketplace add $REMOTE#v0.5.0 && duo plugin install skills@scuba10steve$RP"
reset_home; put_codex 0.4.0 "$R1" v0.4.0
run_status --harness codex
repin_case "repin codex" "To move to v0.5.0, run: codex plugin remove skills@scuba10steve && codex plugin marketplace remove scuba10steve && codex plugin marketplace add $REMOTE --ref v0.5.0 && codex plugin add skills@scuba10steve$RP"
reset_home; put_gemini "$R1" v0.4.0
run_status --harness gemini
repin_case "repin gemini" "To move to v0.5.0, run: gemini extensions uninstall skills && gemini extensions install $REMOTE --ref v0.5.0$RP"
reset_home; put_lock "rfr=$R1:v0.4.0" "pr=$R1:v0.4.0"
run_status --harness opencode
repin_case "repin folder" "To move to v0.5.0, run: npx skills add https://github.com/scuba10steve/skills.git#v0.5.0 -g -a <agent…>$RP"

duo_case "repin duo null revision, version differs" user 0.4.0 null v0.4.0
assert_eq "repin duo norev differs: fields" "unknown,false,[]" "$(rj '.state,.will_update,(.update_commands|tojson)')"
assert_eq "repin duo norev differs: manual" "$DUO_REPIN" "$(q '.installs[0].manual')"
duo_case "repin duo null revision, version equal" user 0.5.0 null v0.4.0
assert_eq "repin duo norev equal: manual null" "null,false" "$(rj '.manual,.will_update')"
claude_case "repin unpinned behind" user 0.4.0 "$R1"
assert_eq "repin unpinned behind: manual null" "behind,null" "$(rj '.state,.manual')"
claude_case "repin pinned current" user 0.5.0 "$R4" v0.5.0
assert_eq "repin pinned current: manual null" "current,null" "$(rj '.state,.manual')"

reset_home; put_lock "pr=$R5" "rfr=$R1:v0.4.0" "my skill=$R1:v0.4.0"
run_status --harness opencode
assert_eq "repin folder with unsafe name among several rows: fallback sentence" "2,pinned,To move to v0.5.0, remove this install and add it again at that tag (see https://github.com/scuba10steve/skills#install).,false" "$(q '.installs | length'),$(frn 1 '.tracking,.manual,.will_update')"
assert_eq "repin text: dash-first source gets the fallback" "To move to v0.5.0, remove this install and add it again at that tag (see https://github.com/scuba10steve/skills#install)." "$(lib us_repin_text claude "-x://y" v0.5.0)"

US_URL="https://example.invalid/some_org/skills_pack.git"
reset_home; put_claude user 0.4.0 "$R1" v0.4.0 "$US_URL"
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$REMOTE.insteadOf" GIT_CONFIG_VALUE_0="$US_URL" UPDATE_REMOTE="$US_URL" run_status_raw --harness claude
assert_eq "underscore source: full command sentence" "To move to v0.5.0, run: claude plugin uninstall skills@scuba10steve && claude plugin marketplace remove scuba10steve && claude plugin marketplace add $US_URL#v0.5.0 && claude plugin install skills@scuba10steve$RP" "$(q '.installs[0].manual')"

UNSAFE_SPACE="$TMPROOT/fixtures/pa ck"; UNSAFE_SEMI="$TMPROOT/fixtures/pa;ck"
cp -R "$REMOTE" "$UNSAFE_SPACE"; cp -R "$REMOTE" "$UNSAFE_SEMI"
for U in "$UNSAFE_SPACE" "$UNSAFE_SEMI"; do
    reset_home; put_claude user 0.4.0 "$R1" v0.4.0 "$U"
    UPDATE_REMOTE="$U" run_status_raw --harness claude
    assert_eq "unsafe source: fallback only" "behind,To move to v0.5.0, remove this install and add it again at that tag (see https://github.com/scuba10steve/skills#install).,false" "$(rj '.state,.manual,.will_update')"
done

echo "update-status.sh: final-review fixes"

reset_home; put_lock "rfr=$R1:v0.4.0" "pr=$R1:v0.4.0"
jq 'del(.skills[].sourceUrl) | .skills[].source = "scuba10steve/skills"' "$HOME/.agents/.skill-lock.json" > "$TMPROOT/lock.tmp" && mv "$TMPROOT/lock.tmp" "$HOME/.agents/.skill-lock.json"
run_status --harness opencode
assert_eq "bare owner/repo source: fallback sentence, not a command" "behind,To move to v0.5.0, remove this install and add it again at that tag (see https://github.com/scuba10steve/skills#install).,false" "$(fr '.state,.manual,.will_update')"

BARE_FALLBACK="To move to v0.5.0, remove this install and add it again at that tag (see https://github.com/scuba10steve/skills#install)."
reset_home; put_claude user 0.4.0 "$R1" v0.4.0
jq '.scuba10steve.source = {source: "github", repo: "scuba10steve/skills", ref: "v0.4.0"}' "$HOME/.claude/plugins/known_marketplaces.json" > "$TMPROOT/mk.tmp" && mv "$TMPROOT/mk.tmp" "$HOME/.claude/plugins/known_marketplaces.json"
run_status --harness claude
assert_eq "claude github/repo source: fallback sentence, no command" "pinned,behind,$BARE_FALLBACK,false,[]" "$(rj '.tracking,.state,.manual,.will_update,(.update_commands|tojson)')"
reset_home; put_codex 0.4.0 "$R1" v0.4.0
sed -i.bak 's|^source = .*|source = "scuba10steve/skills"|' "$HOME/.codex/config.toml"
run_status --harness codex
assert_eq "codex bare owner/repo source: fallback sentence, no command" "pinned,behind,$BARE_FALLBACK,false,[]" "$(rj '.tracking,.state,.manual,.will_update,(.update_commands|tojson)')"

reset_home; put_claude user 0.4.0 "$R1" v0.4.0 "$TMPROOT/nope"
UPDATE_REMOTE="$TMPROOT/nope" run_status_raw --harness claude
assert_eq "offline pinned: row" "other,unknown,false,[],null" "$(rj '.tracking,.state,.will_update,(.update_commands|tojson),.manual')"
assert_eq "offline pinned: only note" "remote unreachable; ref v0.4.0 not checked" "$(q '.installs[0].notes | join("|")')"
assert_eq "offline pinned: no invalid-pin note" "0" "$(q '[.installs[0].notes[] | select(contains("is not a release tag"))] | length')"

AHEADREM="$TMPROOT/fixtures/ahead"
g clone -q "$REMOTE" "$AHEADREM"
g -C "$AHEADREM" checkout -q main
g -C "$AHEADREM" checkout -q -b later
echo later > "$AHEADREM/later.txt"; g -C "$AHEADREM" add -A; g -C "$AHEADREM" commit -q -m "only in the install"
g -C "$AHEADREM" checkout -q main
AHEAD_SHA=$(g -C "$AHEADREM" rev-parse later)
reset_home; put_claude user 0.9.0 "$AHEAD_SHA" "" "$AHEADREM"
UPDATE_REMOTE="$AHEADREM" run_status_raw --harness claude
assert_eq "unpinned ahead: fields" "default-branch,0.5.0,ahead,false,[]" "$(rj '.tracking,.target_version,.state,.will_update,(.update_commands|tojson)')"

reset_home; g init -q "$HOME"; g -C "$HOME" commit -q --allow-empty -m home
put_codex 0.4.0 "$R1"
rm -rf "$(codex_dir)/0.4.0/.git"
run_status --harness codex
assert_eq "codex checkout without .git inside a parent repo: revision null" "null" "$(rj '.revision')"
reset_home; g init -q "$HOME"; g -C "$HOME" commit -q --allow-empty -m home
put_gemini "$R1"
rm -rf "$(gemini_dir)/.git"
run_status --harness gemini
assert_eq "gemini checkout without .git inside a parent repo: revision null" "null" "$(rj '.revision')"

EMPTYREM="$TMPROOT/fixtures/empty.git"
g init -q --bare "$EMPTYREM"
reset_home
UPDATE_REMOTE="$EMPTYREM" run_status_raw
assert_eq "empty remote: unreachable, one error" "0,unreachable,1,true" "$RC,$(q '.remote.status'),$(q '.errors | length'),$(q '.errors[0].text | contains("default branch")')"

reset_home; put_lock "rfr=$R1"
jq '.skills = ({aaa: (.skills.rfr | .source = "x\nscuba10steve/skills" | .sourceUrl = "")} + .skills)' "$HOME/.agents/.skill-lock.json" > "$TMPROOT/lock.tmp" && mv "$TMPROOT/lock.tmp" "$HOME/.agents/.skill-lock.json"
run_status --harness opencode
assert_eq "newline in a source does not shift the index" "1,rfr" "$(q '.installs | length'),$(q '.installs[0].skills | map(.name) | join(",")')"

reset_home; put_claude user 0.4.0 "$R1"
run_status --harness claude
BASE_DOC="$OUT"
GIT_DIR=/nonexistent GIT_WORK_TREE=/nonexistent GIT_INDEX_FILE=/nonexistent UPDATE_REMOTE="$REMOTE" run_status_raw --harness claude
assert_eq "inherited GIT_DIR does not change the document" "$BASE_DOC" "$OUT"

TMPDIR="$TMPROOT/does/not/exist" "$BASH" "$SCRIPT" >"$TMPROOT/mk.out" 2>"$TMPROOT/mk.err"; MK_RC=$?
assert_eq "mktemp failure: exit 1, message on stderr, no document" "1,true,0" "$MK_RC,$([[ -s "$TMPROOT/mk.err" ]] && echo true || echo false),$(wc -c < "$TMPROOT/mk.out" | tr -d ' ')"

echo "update-status.sh: whole-document controls"
reset_home; put_claude user 0.4.0 "$R1"; put_duo user 0.4.0 "$R1"; put_codex 0.5.0 "$R5"; put_gemini "$R1"; put_lock rfr="$R1" pr="$R1"
snap() { (cd "$HOME" && { find . -type f -exec cksum {} + | sort; find . | sort; } | cksum); }
before="$(snap)"
run_status --harness duo
assert_eq "five rows"            "5" "$(q '.installs | length')"
assert_eq "one caller"           "duo" "$(q '[.installs[] | select(.caller) | .harness] | join(",")')"
assert_eq "home untouched"       "$before" "$(snap)"
assert_eq "no commands w/o will" "0" "$(q '[.installs[] | select(.will_update | not) | select(.update_commands != [])] | length')"
assert_eq "commands when will"   "0" "$(q '[.installs[] | select(.will_update) | select(.update_commands == [])] | length')"
assert_eq "no missing keys"      "0" "$(q '[.installs[] | select((has("harness") and has("method") and has("scopes") and has("caller") and has("version") and has("revision") and has("tracking") and has("ref") and has("gate") and has("target") and has("target_sha") and has("target_version") and has("state") and has("will_update") and has("preview") and has("commit_count") and has("commits") and has("update_commands") and has("manual") and has("notes") and has("mixed")) | not)] | length')"
assert_eq "folder command named and safe" "1,0" "$(q '[.installs[] | select(.harness == "skills") | .update_commands[]] as $c | [($c | length), ($c | map(select(test("^npx skills update -g -y [A-Za-z0-9_][A-Za-z0-9._-]*( [A-Za-z0-9_][A-Za-z0-9._-]*)*$") | not)) | length)] | map(tostring) | join(",")')"
UPDATE_REMOTE="$TMPROOT/nope" run_status_raw
assert_eq "offline rows kept"    "5" "$(q '.installs | length')"
assert_eq "offline all unknown"  "unknown" "$(q '[.installs[].state] | unique | join(",")')"
assert_eq "offline no commands"  "0" "$(q '[.installs[] | select(.update_commands != [])] | length')"
assert_eq "offline null targets" "0" "$(q '[.installs[] | select(.target_sha != null or .target_version != null)] | length')"
assert_eq "offline no commits"   "0" "$(q '[.installs[] | select(.commits != [] or .commit_count != 0)] | length')"
assert_eq "offline one error"    "1" "$(q '.errors | length')"
assert_eq "offline home untouched" "$before" "$(snap)"
run_status --harness cursor
assert_eq "cursor marks nothing" "0" "$(q '[.installs[] | select(.caller)] | length')"

FOLDER_CMD_RE='^npx skills update -g -y ([A-Za-z0-9_][A-Za-z0-9._-]*( [A-Za-z0-9_][A-Za-z0-9._-]*)*( --discover)?|--discover --source [A-Za-z0-9._~:/@+][A-Za-z0-9._~:/@+-]*)$'
assert_eq "folder commands were collected" "true" "$([[ $(grep -c . "$TMPROOT/folder-cmds.txt") -gt 10 ]] && echo true || echo false)"
assert_eq "no folder command is the unnamed or unscoped form" "0" "$(grep -Fx -e 'npx skills update -g -y' -e 'npx skills update -g -y --discover' "$TMPROOT/folder-cmds.txt" | grep -c .)"
assert_eq "every folder command matches the allowed shape" "0" "$(grep -E -v "$FOLDER_CMD_RE" "$TMPROOT/folder-cmds.txt" | grep -c .)"

assert_eq "no 'not exercised' in the script" "0" "$(grep -c 'not exercised' "$SCRIPT")"
assert_eq "no bare README pointer in script" "0" "$(grep -c 'the README' "$SCRIPT")"
assert_eq "no emitted command begins with yes |" "0" "$(for h in claude duo codex gemini skills; do lib us_commands "$h" "a b"; done | grep -c '"yes |')"

printf '\nTotal: %d pass, %d fail\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
