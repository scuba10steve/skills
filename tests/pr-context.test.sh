#!/usr/bin/env bash
# pr-context.test.sh — assertions for pr-context.sh
set -uo pipefail

SCRIPT_DIR="$( cd "$(dirname "${BASH_SOURCE[0]}")" && pwd )"
SCRIPT="$SCRIPT_DIR/../skills/pr/scripts/pr-context.sh"
STUB_SRC="$SCRIPT_DIR/pr-context.stub.sh"

TMPHOME="$(mktemp -d "${TMPDIR:-/tmp}/pr-context-test.XXXXXX")"
export HOME="$TMPHOME"
unset XDG_CONFIG_HOME GLAB_DEBUG_HTTP GH_DEBUG DEBUG
trap 'rm -rf "$TMPHOME"' EXIT

PASS=0
FAIL=0
assert_eq() {
    local label="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then PASS=$((PASS+1)); printf '  ok  %s\n' "$label"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n    expected: %q\n    actual:   %q\n' "$label" "$expected" "$actual"; fi
}
assert_contains() {
    local label="$1" needle="$2" haystack="$3"
    if [[ "$haystack" == *"$needle"* ]]; then PASS=$((PASS+1)); printf '  ok  %s\n' "$label"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n    needle:   %q\n    haystack: %q\n' "$label" "$needle" "$haystack"; fi
}
assert_not_contains() {
    local label="$1" needle="$2" haystack="$3"
    if [[ "$haystack" != *"$needle"* ]]; then PASS=$((PASS+1)); printf '  ok  %s\n' "$label"
    else FAIL=$((FAIL+1)); printf '  FAIL %s\n    needle should not appear: %q\n    haystack: %q\n' "$label" "$needle" "$haystack"; fi
}

mkrepo() {
    git init -q -b "${2:-main}" "$1"
    git -C "$1" config user.email t@example.com
    git -C "$1" config user.name t
    git -C "$1" config commit.gpgsign false
}

# mkorigin <dir> <origin url> <default branch> <feature branch commits: yes|no>
mkorigin() {
    local dir="$1" url="$2" def="$3" ahead="$4"
    mkrepo "$dir" "$def"
    git -C "$dir" remote add origin "$url"
    echo base > "$dir/README.md"
    git -C "$dir" add README.md
    git -C "$dir" commit -q -m base
    git -C "$dir" update-ref "refs/remotes/origin/$def" HEAD
    git -C "$dir" symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$def"
    if [[ "$ahead" == yes ]]; then
        git -C "$dir" checkout -q -b feat
        mkdir -p "$dir/src"
        echo pkg > "$dir/src/a.go"
        git -C "$dir" add src/a.go
        git -C "$dir" commit -q -m feat
    fi
}

REPO="$TMPHOME/repo";       mkorigin "$REPO" https://github.com/o/r.git main yes
GLREPO="$TMPHOME/glrepo";   mkorigin "$GLREPO" git@gitlab.example.com:group/project.git master yes
UNKREPO="$TMPHOME/unk";     mkorigin "$UNKREPO" https://code.example.com/x/y main yes
NOAHEAD="$TMPHOME/noahead"; mkorigin "$NOAHEAD" https://github.com/o/r.git main no
DANGLING="$TMPHOME/dangling"; mkorigin "$DANGLING" https://github.com/o/r.git main yes
git -C "$DANGLING" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/gone
NOREMOTE="$TMPHOME/noremote"; mkrepo "$NOREMOTE"
NOTREPO="$TMPHOME/notrepo"; mkdir "$NOTREPO"

FIX="$TMPHOME/fix"; mkdir "$FIX"; export FIX
echo '{"login":"alice"}' > "$FIX/gh-user.json"
echo '{"username":"alice"}' > "$FIX/glab-user.json"

ARGV_LOG="$TMPHOME/argv.log"; : > "$ARGV_LOG"; export ARGV_LOG
STUB="$TMPHOME/stub"; mkdir "$STUB"
cp "$STUB_SRC" "$TMPHOME/forge-stub"
chmod +x "$TMPHOME/forge-stub"
ln -s "$TMPHOME/forge-stub" "$STUB/gh"
ln -s "$TMPHOME/forge-stub" "$STUB/glab"

mkpath() {
    local dir="$1" skip="$2" c p
    mkdir -p "$dir"
    for c in jq git sort grep sed tr cat mktemp basename dirname head rm mv env wc; do
        [[ "$c" == "$skip" ]] && continue
        p=$(command -v "$c") && ln -s "$p" "$dir/$c"
    done
    for c in gh glab; do
        [[ "$c" == "$skip" ]] && continue
        ln -s "$STUB/$c" "$dir/$c"
    done
}
NOJQ="$TMPHOME/nojq"; mkpath "$NOJQ" jq

PATH="$STUB:$PATH"

# run <repo> [args...] -> out and rc of the script
run() { local repo="$1"; shift; rc=0; out=$("$BASH" "$SCRIPT" --repo "$repo" "$@" 2>/dev/null) || rc=$?; }

echo "skeleton"
rc=0; out=$("$BASH" "$SCRIPT" --help 2>&1) || rc=$?
assert_eq "--help exits 0" 0 "$rc"; assert_contains "--help shows usage" "Usage:" "$out"
rc=0; out=$("$BASH" "$SCRIPT" --bogus 2>&1) || rc=$?
assert_eq "unknown flag exits 1" 1 "$rc"
rc=0; out=$("$BASH" "$SCRIPT" --base 2>&1) || rc=$?
assert_eq "--base without value exits 1" 1 "$rc"
rc=0; out=$("$BASH" "$SCRIPT" --verify 2>&1) || rc=$?
assert_eq "--verify without value exits 1" 1 "$rc"
rc=0; out=$(PATH="$NOJQ" "$BASH" "$SCRIPT" --repo "$REPO" 2>&1) || rc=$?
assert_eq "missing jq exits 1" 1 "$rc"
run "$NOTREPO"
assert_eq "not a repo exits 2" 2 "$rc"
run "$NOREMOTE"
assert_eq "no origin exits 2" 2 "$rc"
run "$REPO"
assert_eq "resolve exits 0" 0 "$rc"
assert_eq "full key set" '["changed_files","codeowners","errors","history","me","repo","reviewers","reviewers_source","template","unresolved"]' \
    "$(jq -c 'keys' <<<"$out")"

echo "detection"
out=$(KNOWN_GH=github.com "$BASH" "$SCRIPT" --repo "$REPO")
assert_eq "github forge" github "$(jq -r .repo.forge <<<"$out")"
assert_eq "base main" "main" "$(jq -r .repo.base <<<"$out")"
assert_eq "base_ref" "origin/main" "$(jq -r .repo.base_ref <<<"$out")"
assert_eq "changed files" '["src/a.go"]' "$(jq -c .changed_files <<<"$out")"
assert_eq "no errors on the happy path" '[]' "$(jq -c .errors <<<"$out")"
out=$(KNOWN_GL=gitlab.example.com "$BASH" "$SCRIPT" --repo "$GLREPO")
assert_eq "gitlab forge by auth" gitlab "$(jq -r .repo.forge <<<"$out")"
assert_eq "master fallback" master "$(jq -r .repo.base <<<"$out")"
assert_eq "gitlab path" group/project "$(jq -r .repo.path <<<"$out")"
out=$("$BASH" "$SCRIPT" --repo "$UNKREPO")
assert_eq "unknown host" unknown "$(jq -r .repo.forge <<<"$out")"
assert_eq "unknown forge has no me" null "$(jq -c .me <<<"$out")"
out=$("$BASH" "$SCRIPT" --repo "$REPO" --base release)
assert_eq "--base wins" "release" "$(jq -r .repo.base <<<"$out")"
assert_eq "--base ref" "origin/release" "$(jq -r .repo.base_ref <<<"$out")"
assert_contains "missing base ref is an error" "cannot diff" "$(jq -r '.errors[0].text' <<<"$out")"
out=$("$BASH" "$SCRIPT" --repo "$DANGLING")
assert_eq "dangling origin/HEAD falls through" main "$(jq -r .repo.base <<<"$out")"
out=$("$BASH" "$SCRIPT" --repo "$NOAHEAD")
assert_contains "no commits ahead is an error" "no commits ahead" "$(jq -r '.errors[0].text' <<<"$out")"
assert_eq "no commits ahead leaves changed_files empty" '[]' "$(jq -c .changed_files <<<"$out")"

echo "cli wrapper"
PR_CONTEXT_LIB=1 source "$SCRIPT"
PC_ERRORS="$TMPHOME/errors.jsonl"; : > "$PC_ERRORS"; export PC_ERRORS
: > "$ARGV_LOG"
GLAB_DEBUG_HTTP=1 GH_DEBUG=api DEBUG=1 pc_cli probe gh api --hostname github.com user >/dev/null
assert_contains "debug vars unset" "DBG=unset/unset/unset" "$(cat "$ARGV_LOG")"
assert_eq "redact bounds to 300" 300 "$(printf '%0400d' 0 | pc_redact | wc -c | tr -d ' ')"
assert_eq "redact tokens" "x [redacted] y [redacted] z" "$(printf 'x glpat-abc123 y Bearer tok.en z' | pc_redact)"
assert_eq "redact github tokens" "[redacted] [redacted]" "$(printf 'gho_abc123 ghp_def456' | pc_redact)"
assert_eq "redact then truncate at boundary" 300 "$( { printf '%0295d' 0; printf ' Bearer abcdefghijklmnop'; } | pc_redact | wc -c | tr -d ' ')"
assert_eq "redact 299 chars unchanged" 299 "$(printf '%0299d' 0 | pc_redact | wc -c | tr -d ' ')"
touch "$FIX/fail-me"
: > "$PC_ERRORS"
rc=0; pc_cli probe gh api --hostname github.com user >/dev/null || rc=$?
assert_eq "pc_cli returns the CLI status" 1 "$rc"
assert_eq "pc_cli records the step" probe "$(jq -r .step "$PC_ERRORS")"
assert_eq "pc_cli records the command" "gh api --hostname github.com user" "$(jq -r .command "$PC_ERRORS")"
assert_eq "pc_cli records stderr" boom "$(jq -r .text "$PC_ERRORS")"
rm -f "$FIX/fail-me"
unset PC_ERRORS PR_CONTEXT_LIB

out=$(KNOWN_GH=github.com "$BASH" "$SCRIPT" --repo "$REPO")
assert_eq "me github" alice "$(jq -r .me.login <<<"$out")"
out=$(KNOWN_GL=gitlab.example.com "$BASH" "$SCRIPT" --repo "$GLREPO")
assert_eq "me gitlab" alice "$(jq -r .me.login <<<"$out")"
touch "$FIX/fail-me"
out=$(KNOWN_GH=github.com "$BASH" "$SCRIPT" --repo "$REPO")
assert_eq "me failure is null" null "$(jq -c .me <<<"$out")"
assert_contains "me failure recorded" '"step":"me"' "$(jq -c .errors <<<"$out")"
rm -f "$FIX/fail-me"

echo "target"
PARENT="$TMPHOME/parent.git"
TGREPO="$TMPHOME/tgrepo"; mkorigin "$TGREPO" git@gitlab.example.com:group/fork.git master yes
git clone -q --bare "$TGREPO" "$PARENT"
git -C "$TGREPO" update-ref refs/remotes/origin/master HEAD
printf '{"http_url_to_repo":"file://%s"}\n' "$PARENT" > "$FIX/glab-project.json"
: > "$ARGV_LOG"
out=$(KNOWN_GL=gitlab.example.com "$BASH" "$SCRIPT" --repo "$TGREPO" --target group/parent)
assert_eq "target changed files from parent base" '["src/a.go"]' "$(jq -c .changed_files <<<"$out")"
assert_eq "target base_ref" "FETCH_HEAD:group/parent/master" "$(jq -r .repo.base_ref <<<"$out")"
assert_eq "target reported" group/parent "$(jq -r .repo.target <<<"$out")"
assert_eq "target success has no errors" '[]' "$(jq -c .errors <<<"$out")"
assert_contains "target lookup is url-encoded" "projects/group%2Fparent" "$(cat "$ARGV_LOG")"
out=$(KNOWN_GL=gitlab.example.com "$BASH" "$SCRIPT" --repo "$TGREPO")
assert_eq "no target is null" null "$(jq -c .repo.target <<<"$out")"
assert_eq "negative control: fork origin/master has nothing ahead" '[]' "$(jq -c .changed_files <<<"$out")"
printf '{"http_url_to_repo":"file://%s"}\n' "$TMPHOME/nonexistent.git" > "$FIX/glab-project.json"
out=$(KNOWN_GL=gitlab.example.com "$BASH" "$SCRIPT" --repo "$TGREPO" --target group/parent)
assert_eq "failed fetch: changed_files null" null "$(jq -c .changed_files <<<"$out")"
assert_eq "failed fetch: base_ref null" null "$(jq -c .repo.base_ref <<<"$out")"
assert_eq "failed fetch: target still reported" group/parent "$(jq -r .repo.target <<<"$out")"
assert_contains "failed fetch recorded" '"step":"target"' "$(jq -c .errors <<<"$out")"
assert_not_contains "failed fetch did not fall back to fork origin" "no commits ahead" "$(jq -c .errors <<<"$out")"
touch "$FIX/fail-project"
out=$(KNOWN_GL=gitlab.example.com "$BASH" "$SCRIPT" --repo "$TGREPO" --target group/parent)
assert_eq "failed lookup: changed_files null" null "$(jq -c .changed_files <<<"$out")"
assert_contains "failed lookup recorded" '"step":"target"' "$(jq -c .errors <<<"$out")"
assert_not_contains "failed lookup did not fall back" "no commits ahead" "$(jq -c .errors <<<"$out")"
rm -f "$FIX/fail-project"
GHT="$TMPHOME/ght"; mkorigin "$GHT" https://github.com/o/fork.git main yes
GHPARENT="$TMPHOME/ghparent.git"; git clone -q --bare "$GHT" "$GHPARENT"
git -C "$GHT" update-ref refs/remotes/origin/main HEAD
printf '{"clone_url":"file://%s"}\n' "$GHPARENT" > "$FIX/gh-project.json"
out=$(KNOWN_GH=github.com "$BASH" "$SCRIPT" --repo "$GHT" --target up/parent)
assert_eq "github target changed files" '["src/a.go"]' "$(jq -c .changed_files <<<"$out")"

echo
printf 'PASS=%d FAIL=%d\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
