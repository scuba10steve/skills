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
echo '[]' > "$FIX/gh-pr-list.json"
echo '[]' > "$FIX/glab-mrs.json"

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
assert_eq "head is the current branch" feat "$(jq -r .repo.head <<<"$out")"
assert_eq "no errors on the happy path" '[]' "$(jq -c .errors <<<"$out")"
out=$(KNOWN_GL=gitlab.example.com "$BASH" "$SCRIPT" --repo "$GLREPO")
assert_eq "gitlab forge by auth" gitlab "$(jq -r .repo.forge <<<"$out")"
assert_eq "master fallback" master "$(jq -r .repo.base <<<"$out")"
assert_eq "gitlab path" group/project "$(jq -r .repo.path <<<"$out")"
out=$("$BASH" "$SCRIPT" --repo "$UNKREPO")
assert_eq "unknown host" unknown "$(jq -r .repo.forge <<<"$out")"
assert_eq "unknown forge has no me" null "$(jq -c .me <<<"$out")"
assert_eq "unknown forge -> blocked" blocked "$(jq -r .reviewers_source <<<"$out")"
assert_eq "unknown forge has no reviewers" '[]' "$(jq -c .reviewers <<<"$out")"
assert_eq "unknown forge records every lookup" '["me","codeowners","reviewers","template"]' "$(jq -c '[.errors[].step]' <<<"$out")"
assert_eq "unknown forge error text" "forge unknown: code.example.com is not known to gh or glab" "$(jq -r '.errors[0].text' <<<"$out")"
assert_eq "unknown forge codeowners is an error" error "$(jq -r .codeowners.status <<<"$out")"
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
assert_eq "redact fine-grained and gitlab job/deploy/runner tokens" "[redacted] [redacted] [redacted] [redacted]" "$(printf 'github_pat_11AB_cd glptt-abc gldt-def glrt-ghi' | pc_redact)"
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
assert_eq "me github source" "gh api user" "$(jq -r .me.source <<<"$out")"
out=$(KNOWN_GL=gitlab.example.com "$BASH" "$SCRIPT" --repo "$GLREPO")
assert_eq "me gitlab" alice "$(jq -r .me.login <<<"$out")"
assert_eq "me gitlab source" "glab api user" "$(jq -r .me.source <<<"$out")"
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
printf '{"http_url_to_repo":"file://%s","ssh_url_to_repo":"file://%s"}\n' "$TMPHOME/nonexistent.git" "$PARENT" > "$FIX/glab-project.json"
out=$(KNOWN_GL=gitlab.example.com "$BASH" "$SCRIPT" --repo "$TGREPO" --target group/parent)
assert_eq "ssh origin fetches the target over ssh_url_to_repo" '["src/a.go"]' "$(jq -c .changed_files <<<"$out")"
TGHTTPS="$TMPHOME/tghttps"; mkorigin "$TGHTTPS" https://gitlab.example.com/group/fork.git master yes
printf '{"http_url_to_repo":"file://%s","ssh_url_to_repo":"file://%s"}\n' "$PARENT" "$TMPHOME/nonexistent.git" > "$FIX/glab-project.json"
out=$(KNOWN_GL=gitlab.example.com "$BASH" "$SCRIPT" --repo "$TGHTTPS" --target group/parent)
assert_not_contains "negative control: https origin fetches http_url_to_repo" '"step":"target"' "$(jq -c .errors <<<"$out")"
printf '{"http_url_to_repo":"file://%s"}\n' "$PARENT" > "$FIX/glab-project.json"
out=$(KNOWN_GL=gitlab.example.com "$BASH" "$SCRIPT" --repo "$TGREPO" --target group/parent)
assert_eq "ssh origin without ssh_url_to_repo falls back to http" '["src/a.go"]' "$(jq -c .changed_files <<<"$out")"
GHT="$TMPHOME/ght"; mkorigin "$GHT" https://github.com/o/fork.git main yes
GHPARENT="$TMPHOME/ghparent.git"; git clone -q --bare "$GHT" "$GHPARENT"
git -C "$GHT" update-ref refs/remotes/origin/main HEAD
printf '{"clone_url":"file://%s"}\n' "$GHPARENT" > "$FIX/gh-project.json"
out=$(KNOWN_GH=github.com "$BASH" "$SCRIPT" --repo "$GHT" --target up/parent)
assert_eq "github target changed files" '["src/a.go"]' "$(jq -c .changed_files <<<"$out")"

echo "resolve"
# mke2e <dir> <origin url> <codeowners path|""> <codeowners text> <template path|""> : metadata on main, src/a.go on feat
mke2e() {
    local dir="$1"
    mkorigin "$dir" "$2" main no
    if [[ -n "$3" ]]; then mkdir -p "$dir/$(dirname "$3")"; printf '%s' "$4" > "$dir/$3"; fi
    if [[ -n "$5" ]]; then mkdir -p "$dir/$(dirname "$5")"; echo "tpl body" > "$dir/$5"; fi
    git -C "$dir" add -A
    git -C "$dir" commit -q --allow-empty -m meta
    git -C "$dir" update-ref refs/remotes/origin/main HEAD
    git -C "$dir" checkout -q -b feat
    mkdir -p "$dir/src"; echo pkg > "$dir/src/a.go"
    git -C "$dir" add src/a.go
    git -C "$dir" commit -q -m feat
}
E2E_GH="$TMPHOME/e2e_gh";   mke2e "$E2E_GH" https://github.com/o/r.git .github/CODEOWNERS $'*.go @bob @org/team\n' .github/pull_request_template.md
E2E_GL="$TMPHOME/e2e_gl";   mke2e "$E2E_GL" git@gitlab.example.com:group/project.git CODEOWNERS $'[Maint]\nsrc/ @@maintainer\n[Infra] @dan\nsrc/\n!src/a.go\n' .gitlab/merge_request_templates/Default.md
E2E_NOCO="$TMPHOME/e2e_noco"; mke2e "$E2E_NOCO" https://github.com/o/r.git "" "" ""
E2E_ERR="$TMPHOME/e2e_err"; mke2e "$E2E_ERR" https://github.com/o/r.git CODEOWNERS $'*.go @bob\n' ""
e2e() { local repo="$1"; shift; : > "$ARGV_LOG"; rc=0; out=$(KNOWN_GL=gitlab.example.com "$BASH" "$SCRIPT" --repo "$repo" "$@" 2>/dev/null) || rc=$?; }
mkmembers_fix() { printf '[{"username":"alice","access_level":50},{"username":"bob","access_level":40},{"username":"carol","access_level":40},{"username":"dan","access_level":30}]\n' > "$FIX/glab-members-p1.json"; }
printf 'bob\n' > "$FIX/gh-collaborators.txt"
e2e "$E2E_GH"
assert_eq "github codeowners source" codeowners "$(jq -r .reviewers_source <<<"$out")"
assert_eq "github reviewers" '["bob","org/team"]' "$(jq -c '[.reviewers[].login]' <<<"$out")"
assert_eq "github history not consulted" "" "$(grep 'pr list' "$ARGV_LOG")"
assert_eq "github codeowners status" ok "$(jq -r .codeowners.status <<<"$out")"
assert_eq "github codeowners path" .github/CODEOWNERS "$(jq -r .codeowners.path <<<"$out")"
assert_eq "github codeowners ref" origin/main "$(jq -r .codeowners.ref <<<"$out")"
assert_eq "github match row" '[{"file":"src/a.go","pattern":"*.go","line":1}]' "$(jq -c '[.codeowners.matches[]|{file,pattern,line}]' <<<"$out")"
assert_eq "github history is null" null "$(jq -c .history <<<"$out")"
assert_eq "github template found" ok "$(jq -r .template.status <<<"$out")"
assert_eq "github template ref" origin/main "$(jq -r .template.ref <<<"$out")"
assert_eq "github no errors" '[]' "$(jq -c .errors <<<"$out")"
assert_eq "github unresolved empty" '[]' "$(jq -c .unresolved <<<"$out")"
mkmembers_fix
e2e "$E2E_GL"
assert_eq "gitlab codeowners source" codeowners "$(jq -r .reviewers_source <<<"$out")"
assert_eq "gitlab role expanded" '["bob","carol"]' "$(jq -c '[.reviewers[]|select(.sources[0].token=="@@maintainer").login]' <<<"$out")"
assert_eq "gitlab author not a reviewer" 0 "$(jq '[.reviewers[]|select(.login=="alice")]|length' <<<"$out")"
assert_eq "gitlab excluded section contributes nothing" '[]' "$(jq -c '[.reviewers[]|select(.login=="dan")]' <<<"$out")"
assert_eq "gitlab excluded row kept" '{"section":"Infra","owners":[],"excluded":true}' "$(jq -c '.codeowners.matches[]|select(.excluded)|{section,owners,excluded}' <<<"$out")"
assert_eq "gitlab sections" '["Code Owners","Maint","Infra"]' "$(jq -c '[.codeowners.sections[].name]' <<<"$out")"
assert_eq "gitlab template from base" .gitlab/merge_request_templates/Default.md "$(jq -r .template.path <<<"$out")"
assert_eq "gitlab history not consulted" "" "$(grep 'merge_requests' "$ARGV_LOG")"
printf '[{"number":1,"reviews":[{"author":{"login":"carol"}}]}]\n' > "$FIX/gh-pr-list.json"
printf 'carol\n' > "$FIX/gh-collaborators.txt"
e2e "$E2E_NOCO"
assert_eq "no codeowners status" missing "$(jq -r .codeowners.status <<<"$out")"
assert_eq "no codeowners worktree_only false" false "$(jq .codeowners.worktree_only <<<"$out")"
assert_eq "no codeowners -> history" history "$(jq -r .reviewers_source <<<"$out")"
assert_eq "no codeowners template missing" missing "$(jq -r .template.status <<<"$out")"
echo "[]" > "$FIX/gh-pr-list.json"
e2e "$E2E_NOCO"
assert_eq "no history candidates -> none" none "$(jq -r .reviewers_source <<<"$out")"
assert_eq "empty history still reported" '{"sampled":0,"state":"merged","threshold":0,"candidates":[]}' "$(jq -c .history <<<"$out")"
printf '[{"number":1,"reviews":[{"author":{"login":"carol"}}]},{"number":2,"reviews":[{"author":{"login":"carol"}}]}]\n' > "$FIX/gh-pr-list.json"
printf 'carol\n' > "$FIX/gh-collaborators.txt"
e2e "$E2E_NOCO"
assert_eq "history reviewers" '["carol"]' "$(jq -c '[.reviewers[].login]' <<<"$out")"
assert_eq "history reviewer row" '{"login":"carol","kind":"user","eligibility":"eligible","sources":[{"kind":"history","count":2}]}' "$(jq -c '.reviewers[0]' <<<"$out")"
printf '[{"number":1,"reviews":[{"author":{"login":"carol"}},{"author":{"login":"dan"}}]},{"number":2,"reviews":[{"author":{"login":"carol"}},{"author":{"login":"dan"}}]}]\n' > "$FIX/gh-pr-list.json"
e2e "$E2E_NOCO"
assert_eq "history candidate checked for eligibility" '["carol"]' "$(jq -c '[.reviewers[]|select(.eligibility=="eligible").login]' <<<"$out")"
assert_eq "ineligible history candidate named" '["dan"]' "$(jq -c '[.reviewers[]|select(.eligibility=="ineligible").login]' <<<"$out")"
assert_eq "ineligible one does not stop history source" history "$(jq -r .reviewers_source <<<"$out")"
: > "$FIX/gh-collaborators.txt"
e2e "$E2E_NOCO"
assert_eq "all history candidates ineligible -> none" none "$(jq -r .reviewers_source <<<"$out")"
assert_eq "ineligible rows still emitted" '["carol","dan"]' "$(jq -c '[.reviewers[].login]' <<<"$out")"
touch "$FIX/fail-collab"
e2e "$E2E_NOCO"
assert_eq "history eligibility unknown -> blocked" blocked "$(jq -r .reviewers_source <<<"$out")"
assert_eq "history unknown clears reviewers" '[]' "$(jq -c .reviewers <<<"$out")"
assert_eq "document on tls failure" 0 "$rc"
assert_contains "tls text kept" "x509: OSStatus -26276" "$(jq -r '.errors[0].text' <<<"$out")"
touch "$FIX/fail-history"
rm -f "$FIX/fail-collab"
e2e "$E2E_NOCO"
assert_eq "history lookup failure -> blocked" blocked "$(jq -r .reviewers_source <<<"$out")"
assert_eq "history lookup failure leaves history null" null "$(jq -c .history <<<"$out")"
rm -f "$FIX/fail-history"
printf 'bob\n' > "$FIX/gh-collaborators.txt"
touch "$FIX/fail-collab"
e2e "$E2E_ERR"
assert_eq "codeowners eligibility unknown -> blocked" blocked "$(jq -r .reviewers_source <<<"$out")"
assert_eq "blocked clears reviewers" '[]' "$(jq -c .reviewers <<<"$out")"
assert_eq "blocked has no history call" "" "$(grep 'pr list' "$ARGV_LOG")"
assert_eq "blocked keeps errors" 1 "$(jq '.errors|length' <<<"$out")"
assert_eq "blocked keeps the unresolved token" '"@bob"' "$(jq -c '.unresolved[0].token' <<<"$out")"
assert_eq "blocked keeps matches" 1 "$(jq '.codeowners.matches|length' <<<"$out")"
rm -f "$FIX/fail-collab"
e2e "$E2E_ERR"
assert_eq "negative control: eligible codeowner resolves" codeowners "$(jq -r .reviewers_source <<<"$out")"
assert_eq "negative control: no unresolved" '[]' "$(jq -c .unresolved <<<"$out")"
# mknest <dir> <changed path> : docs/* owned by bob on main, <changed path> committed on feat
mknest() {
    mke2e "$1" https://github.com/o/r.git .github/CODEOWNERS $'docs/* @bob\n' ""
    mkdir -p "$1/$(dirname "$2")"; echo x > "$1/$2"
    git -C "$1" add -A
    git -C "$1" commit -q -m nested
}
E2E_NEST="$TMPHOME/e2e_nest"; mknest "$E2E_NEST" docs/sub/deep.md
E2E_FLAT="$TMPHOME/e2e_flat"; mknest "$E2E_FLAT" docs/a.md
e2e "$E2E_NEST"
assert_eq "dir/* owner does not own a nested change" '[]' "$(jq -c .codeowners.matches <<<"$out")"
assert_eq "dir/* nested change gives no codeowners reviewer" '[]' "$(jq -c '[.reviewers[]|select(.sources[].kind=="codeowners")]' <<<"$out")"
e2e "$E2E_FLAT"
assert_eq "negative control: dir/* owns a direct child" codeowners "$(jq -r .reviewers_source <<<"$out")"
E2E_ME="$TMPHOME/e2e_me"; mke2e "$E2E_ME" https://github.com/o/r.git .github/CODEOWNERS $'*.go @alice @bob\n' ""
printf 'alice\nbob\n' > "$FIX/gh-collaborators.txt"
touch "$FIX/fail-me"
e2e "$E2E_ME"
assert_eq "unknown caller -> blocked" blocked "$(jq -r .reviewers_source <<<"$out")"
assert_eq "unknown caller requests nobody" '[]' "$(jq -c .reviewers <<<"$out")"
rm -f "$FIX/fail-me"
e2e "$E2E_ME"
assert_eq "negative control: known caller -> codeowners" codeowners "$(jq -r .reviewers_source <<<"$out")"
assert_eq "negative control: known caller removed" '["bob"]' "$(jq -c '[.reviewers[].login]' <<<"$out")"
E2E_UNI="$TMPHOME/e2e_uni"; mke2e "$E2E_UNI" https://github.com/o/r.git .github/CODEOWNERS $'*.md @bob\n' ""
echo x > "$E2E_UNI/café.md"
git -C "$E2E_UNI" add -A
git -C "$E2E_UNI" commit -q -m uni
e2e "$E2E_UNI"
assert_contains "non-ascii changed path unquoted" '"café.md"' "$(jq -c .changed_files <<<"$out")"
assert_eq "non-ascii changed path owned by codeowners" codeowners "$(jq -r .reviewers_source <<<"$out")"
printf '[{"number":1,"reviews":[{"author":{"login":"carol"}}]}]\n' > "$FIX/gh-pr-list.json"
printf 'carol\n' > "$FIX/gh-collaborators.txt"
e2e "$E2E_NOCO" --base release
assert_eq "diff failure leaves changed_files null" null "$(jq -c .changed_files <<<"$out")"
assert_eq "diff failure -> blocked, no history guess" blocked "$(jq -r .reviewers_source <<<"$out")"
assert_eq "diff failure clears reviewers" '[]' "$(jq -c .reviewers <<<"$out")"
assert_eq "diff failure makes no history call" "" "$(grep 'pr list' "$ARGV_LOG")"
e2e "$E2E_NOCO"
assert_eq "negative control: diff ok gives history" history "$(jq -r .reviewers_source <<<"$out")"
E2E_GHT="$TMPHOME/e2e_ght"; mke2e "$E2E_GHT" https://github.com/o/fork.git "" "" ""
printf '*.go @bob\n' > "$E2E_GHT/CODEOWNERS"
mkdir -p "$E2E_GHT/.github"; echo wt > "$E2E_GHT/.github/pull_request_template.md"
GHP="$TMPHOME/e2e_ghp.git"; git clone -q --bare "$E2E_GHT" "$GHP"
printf '{"clone_url":"file://%s"}\n' "$GHP" > "$FIX/gh-project.json"
e2e "$E2E_GHT"
assert_eq "negative control: fork worktree CODEOWNERS seen without target" true "$(jq .codeowners.worktree_only <<<"$out")"
e2e "$E2E_GHT" --target up/parent
assert_eq "github --target codeowners worktree_only false" false "$(jq .codeowners.worktree_only <<<"$out")"
assert_eq "github --target codeowners missing" missing "$(jq -r .codeowners.status <<<"$out")"
assert_eq "github --target template worktree_only false" false "$(jq .template.worktree_only <<<"$out")"
rm -f "$FIX/gh-project.json"
rm -f "$FIX/gh-collaborators.txt"
echo '[]' > "$FIX/gh-pr-list.json"

echo "target routing"
PARENT2="$TMPHOME/parent2.git"; git clone -q --bare "$E2E_GL" "$PARENT2"
printf '{"http_url_to_repo":"file://%s"}\n' "$PARENT2" > "$FIX/glab-project.json"
PD="$FIX/group%2Fparent"; mkdir "$PD"
printf '[{"username":"carol","access_level":40}]\n' > "$PD/glab-members-p1.json"
printf '[{"reviewers":[{"username":"carol"}]}]\n' > "$PD/glab-mrs.json"
printf '[{"name":"Default.md","type":"blob","path":".gitlab/merge_request_templates/Default.md"}]' > "$PD/glab-tree.json"
jq -nc --arg c "$(printf 'parent tpl\n' | base64)" '{content: $c}' > "$PD/glab-file-Default.md.json"
printf '[{"username":"bob","access_level":40}]\n' > "$FIX/glab-members-p1.json"
printf '[{"reviewers":[{"username":"bob"}]}]\n' > "$FIX/glab-mrs.json"
e2e "$E2E_GL" --target group/parent
assert_eq "--target uses api for codeowners" "api:group/parent@main" "$(jq -r .codeowners.ref <<<"$out")"
assert_eq "--target missing codeowners on parent" missing "$(jq -r .codeowners.status <<<"$out")"
assert_eq "--target template from parent" "api:group/parent@main" "$(jq -r .template.ref <<<"$out")"
assert_eq "--target template body from parent" "parent tpl" "$(jq -r .template.body <<<"$out")"
assert_eq "--target history reviewers from parent" '["carol"]' "$(jq -c '[.reviewers[].login]' <<<"$out")"
assert_eq "--target members from parent" 1 "$(grep -c 'projects/group%2Fparent/members/all' "$ARGV_LOG")"
assert_eq "--target history from parent" 1 "$(grep -c 'projects/group%2Fparent/merge_requests' "$ARGV_LOG")"
assert_eq "--target never touches origin project api" 0 "$(grep -c 'group%2Fproject' "$ARGV_LOG")"
assert_eq "--target changed files" '["src/a.go"]' "$(jq -c .changed_files <<<"$out")"
printf '*.go @bob @carol\n' | base64 | jq -Rc '{content: .}' > "$PD/glab-file-CODEOWNERS.json"
e2e "$E2E_GL" --target group/parent
assert_eq "--target codeowners found on parent" ok "$(jq -r .codeowners.status <<<"$out")"
assert_eq "--target codeowners path" CODEOWNERS "$(jq -r .codeowners.path <<<"$out")"
assert_eq "--target reviewers from parent members" '["carol"]' "$(jq -c '[.reviewers[]|select(.eligibility=="eligible").login]' <<<"$out")"
assert_eq "--target origin-only member is ineligible" '["bob"]' "$(jq -c '[.reviewers[]|select(.eligibility=="ineligible").login]' <<<"$out")"
assert_eq "--target codeowners source" codeowners "$(jq -r .reviewers_source <<<"$out")"
assert_eq "--target codeowners lookup avoids origin" 0 "$(grep -c 'group%2Fproject' "$ARGV_LOG")"
touch "$FIX/fail-file"
e2e "$E2E_GL" --target group/parent
assert_eq "api codeowners failure -> error" error "$(jq -r .codeowners.status <<<"$out")"
assert_eq "api codeowners failure -> blocked" blocked "$(jq -r .reviewers_source <<<"$out")"
assert_eq "api codeowners failure has no history call" "" "$(grep 'merge_requests' "$ARGV_LOG")"
assert_eq "api codeowners failure clears reviewers" '[]' "$(jq -c .reviewers <<<"$out")"
assert_eq "template lookup failure is missing, not a new status" missing "$(jq -r .template.status <<<"$out")"
rm -f "$FIX/fail-file"
printf '{"http_url_to_repo":"file://%s"}\n' "$TMPHOME/nonexistent2.git" > "$FIX/glab-project.json"
e2e "$E2E_GL" --target group/parent
assert_eq "--target fetch failure nulls files" null "$(jq -c .changed_files <<<"$out")"
assert_eq "--target fetch failure nulls base_ref" null "$(jq -c .repo.base_ref <<<"$out")"
assert_eq "--target fetch failure keeps api codeowners" ok "$(jq -r .codeowners.status <<<"$out")"
assert_eq "--target fetch failure -> blocked" blocked "$(jq -r .reviewers_source <<<"$out")"
assert_eq "--target fetch failure clears reviewers" '[]' "$(jq -c .reviewers <<<"$out")"
assert_eq "--target fetch failure has no matches" '[]' "$(jq -c .codeowners.matches <<<"$out")"
assert_eq "--target fetch failure makes no history call" "" "$(grep 'merge_requests' "$ARGV_LOG")"
rm -rf "$PD" "$FIX/glab-project.json" "$FIX/glab-members-p1.json" "$FIX/glab-mrs.json"
echo '[]' > "$FIX/glab-mrs.json"

echo "verify"
CAP="$SCRIPT_DIR/fixtures/pr-context"
cp "$CAP/gh-pr-view.json" "$FIX/gh-pr-view.json"
cp "$CAP/glab-mr-view.json" "$FIX/glab-mr-view.json"
ghpr() { printf '{"assignees":%s,"reviewRequests":%s,"reviews":%s,"isDraft":%s}\n' "$1" "$2" "$3" "$4" > "$FIX/gh-pr-view.json"; }
ghpr '[{"login":"alice"}]' '[{"__typename":"User","login":"zed"}]' '[]' false
e2e "$REPO" --verify 7 --expect-assignee alice --expect-reviewers zed
assert_eq "ok exit 0" 0 "$rc"; assert_eq "ok true" true "$(jq .ok <<<"$out")"
assert_eq "gh pr view command" "gh pr view 7 -R github.com/o/r --json assignees,reviewRequests,reviews,isDraft" "$(grep 'pr view' "$ARGV_LOG" | sed 's/ DBG=.*//')"
assert_eq "document number" 7 "$(jq .number <<<"$out")"
assert_eq "document reviewers" '[{"login":"zed","kind":"user","state":"requested"}]' "$(jq -c .reviewers <<<"$out")"
assert_eq "document expected" '{"assignee":"alice","reviewers":["zed"]}' "$(jq -c .expected <<<"$out")"
assert_eq "no resolve document in verify mode" null "$(jq '.repo' <<<"$out")"
e2e "$REPO" --verify 7 --expect-assignee bob --expect-reviewers zed
assert_eq "missing assignee exit 3" 3 "$rc"; assert_eq "missing assignee flagged" true "$(jq .missing.assignee <<<"$out")"
assert_eq "missing assignee leaves ok false" false "$(jq .ok <<<"$out")"
e2e "$REPO" --verify 7 --expect-assignee ALICE --expect-reviewers ZED
assert_eq "logins compare ignoring case" 0 "$rc"
e2e "$REPO" --verify 7 --expect-assignee alice --expect-reviewers zed,yan
assert_eq "missing reviewer exit 3" 3 "$rc"; assert_eq "missing reviewer named" '["yan"]' "$(jq -c .missing.reviewers <<<"$out")"
ghpr '[{"login":"alice"}]' '[]' '[]' false
e2e "$REPO" --verify 7 --expect-assignee alice --expect-reviewers zed
assert_eq "missing reviewer exit 3 (none requested)" 3 "$rc"; assert_eq "missing reviewer zed named" '["zed"]' "$(jq -c .missing.reviewers <<<"$out")"
ghpr '[{"login":"alice"}]' '[{"__typename":"User","login":"zed"}]' '[]' false
e2e "$REPO" --verify 7 --expect-assignee alice --expect-reviewers zed
assert_eq "same input passes" 0 "$rc"
ghpr '[{"login":"alice"}]' '[]' '[{"author":{"login":"erin"},"state":"APPROVED"}]' false
e2e "$REPO" --verify 7 --expect-assignee alice --expect-reviewers erin
assert_eq "reviewed counts as present" 0 "$rc"
assert_eq "reviewed row state" '[{"login":"erin","kind":"user","state":"reviewed"}]' "$(jq -c .reviewers <<<"$out")"
ghpr '[{"login":"alice"}]' '[{"__typename":"Team","name":"Team","slug":"team"}]' '[]' false
e2e "$REPO" --verify 7 --expect-assignee alice --expect-reviewers o/team
assert_eq "team expectation passes" 0 "$rc"
assert_eq "team normalised" "o/team" "$(jq -r '.reviewers[]|select(.kind=="team").login' <<<"$out")"
ghpr '[{"login":"alice"}]' '[{"login":"zed"}]' '[{"author":{"login":"erin"},"state":"APPROVED"}]' true
e2e "$REPO" --verify 7 --expect-assignee alice --expect-reviewers zed
assert_eq "unexpected reported" '["erin"]' "$(jq -c .unexpected.reviewers <<<"$out")"
assert_eq "unexpected does not fail" 0 "$rc"
assert_eq "row without typename is a user" user "$(jq -r '.reviewers[]|select(.login=="zed").kind' <<<"$out")"
assert_eq "github draft read" true "$(jq .draft <<<"$out")"
e2e "$REPO" --verify 7 --expect-assignee alice --expect-reviewers ""
assert_eq "expect empty string" '["zed","erin"]' "$(jq -c .unexpected.reviewers <<<"$out")"
assert_eq "expect empty string expected" '[]' "$(jq -c .expected.reviewers <<<"$out")"
assert_eq "expect empty string passes" 0 "$rc"
e2e "$REPO" --verify 7 --expect-assignee alice --expect-reviewers "zed, erin"
assert_eq "expect list trims spaces" '[]' "$(jq -c .missing.reviewers <<<"$out")"
assert_eq "expect list trims spaces passes" 0 "$rc"
e2e "$REPO" --verify 7
assert_eq "no expect -> null ok" null "$(jq .ok <<<"$out")"
assert_eq "no expect -> null expected" null "$(jq .expected <<<"$out")"
assert_eq "no expect -> exit 0" 0 "$rc"
assert_eq "no expect -> empty missing" '{"assignee":false,"reviewers":[]}' "$(jq -c .missing <<<"$out")"
assert_eq "no expect -> unexpected computed" '["zed","erin"]' "$(jq -c .unexpected.reviewers <<<"$out")"
e2e "$REPO" --verify 7 --expect-reviewers zed
assert_eq "assignee not expected -> not checked" 0 "$rc"
assert_eq "assignee not expected -> unexpected listed" '["alice"]' "$(jq -c .unexpected.assignees <<<"$out")"
ghpr '[{"login":"alice"},{"login":"frank"}]' '[]' '[]' false
e2e "$REPO" --verify 7 --expect-assignee alice --expect-reviewers ""
assert_eq "unexpected assignee reported" '["frank"]' "$(jq -c .unexpected.assignees <<<"$out")"
assert_eq "unexpected assignee does not fail" 0 "$rc"
touch "$FIX/fail-verify"
e2e "$REPO" --verify 42 --expect-assignee alice --expect-reviewers zed
assert_eq "unreadable exit 2" 2 "$rc"
assert_eq "unreadable claims nothing missing" '{"assignee":false,"reviewers":[]}' "$(jq -c .missing <<<"$out")"
assert_eq "unreadable claims nothing unexpected" '{"assignees":[],"reviewers":[]}' "$(jq -c .unexpected <<<"$out")"
assert_eq "unreadable still emits document" 42 "$(jq .number <<<"$out")"
assert_eq "unreadable draft null" null "$(jq .draft <<<"$out")"
assert_eq "unreadable ok null" null "$(jq .ok <<<"$out")"
assert_eq "unreadable empty arrays" '[[],[]]' "$(jq -c '[.assignees, .reviewers]' <<<"$out")"
assert_contains "unreadable records error" '"step":"verify"' "$(jq -c .errors <<<"$out")"
assert_contains "unreadable error text" "HTTP 500" "$(jq -c .errors <<<"$out")"
rm -f "$FIX/fail-verify"
ghpr '[{"login":"alice"}]' '[{"foo":1},{"__typename":"User","login":"zed"}]' '[{"author":null,"state":"APPROVED"}]' false
e2e "$REPO" --verify 7 --expect-assignee alice --expect-reviewers zed
assert_eq "login-less row dropped, document emitted" '[{"login":"zed","kind":"user","state":"requested"}]' "$(jq -c .reviewers <<<"$out")"
assert_eq "login-less row leaves check intact" 0 "$rc"
assert_eq "login-less row leaves assignees intact" '["alice"]' "$(jq -c .assignees <<<"$out")"
printf 'this is not json\n' > "$FIX/gh-pr-view.json"
e2e "$REPO" --verify 7 --expect-assignee alice
assert_eq "unparseable payload exit 2" 2 "$rc"
assert_eq "unparseable payload still emits document" 7 "$(jq .number <<<"$out")"
assert_eq "unparseable payload ok null" null "$(jq .ok <<<"$out")"
assert_contains "unparseable payload records error" '"step":"verify"' "$(jq -c .errors <<<"$out")"
e2e "$GLREPO" --verify 1 --expect-assignee alice --expect-reviewers alice
assert_eq "gitlab ok exit 0" 0 "$rc"
assert_eq "gitlab mr view command" "glab mr view 1 -R gitlab.example.com/group/project -F json" "$(grep 'mr view' "$ARGV_LOG" | sed 's/ DBG=.*//')"
assert_eq "gitlab draft read" false "$(jq .draft <<<"$out")"
assert_eq "gitlab reviewers" '[{"login":"alice","kind":"user","state":"requested"}]' "$(jq -c .reviewers <<<"$out")"
assert_eq "gitlab assignees" '["alice"]' "$(jq -c .assignees <<<"$out")"
jq '.draft = true | .reviewers = [{"username":"bob"}]' "$CAP/glab-mr-view.json" > "$FIX/glab-mr-view.json"
e2e "$GLREPO" --verify 1 --expect-assignee alice --expect-reviewers alice
assert_eq "gitlab draft true" true "$(jq .draft <<<"$out")"
assert_eq "gitlab missing reviewer exit 3" 3 "$rc"
assert_eq "gitlab missing reviewer named" '["alice"]' "$(jq -c .missing.reviewers <<<"$out")"
assert_eq "gitlab unexpected reviewer" '["bob"]' "$(jq -c .unexpected.reviewers <<<"$out")"
cp "$CAP/glab-mr-view.json" "$FIX/glab-mr-view.json"
printf '{"http_url_to_repo":"file://%s"}\n' "$TMPHOME/nonexistent3.git" > "$FIX/glab-project.json"
e2e "$GLREPO" --verify 1 --target group/parent
assert_eq "--target verify reads the parent mr" "glab mr view 1 -R gitlab.example.com/group/parent -F json" "$(grep 'mr view' "$ARGV_LOG" | sed 's/ DBG=.*//')"
assert_eq "--target verify exit 0" 0 "$rc"
rm -f "$FIX/glab-project.json" "$FIX/gh-pr-view.json" "$FIX/glab-mr-view.json"

echo "codeowners parse"
PR_CONTEXT_LIB=1 source "$SCRIPT"
# co_git <root> <forge> <base_ref>, co_api <host> <project> <base>: pc_codeowners_find on a git or api source
co_git() { pc_src_init git "$1" "$3" "" "" ""; pc_codeowners_find "$2"; }
co_api() { pc_src_init api "" "" "$1" "$2" "$3"; pc_codeowners_find gitlab; }
# tpl_git <forge> <root> <base_ref>, tpl_api <host> <project> <base>: pc_template_find on a git or api source
tpl_git() { pc_src_init git "$2" "$3" "" "" ""; pc_template_find "$1"; }
tpl_api() { pc_src_init api "" "" "$1" "$2" "$3"; pc_template_find gitlab; }
mkco() {
    local dir="$1"; shift
    local f
    mkrepo "$dir"
    echo base > "$dir/README.md"
    for f in "$@"; do mkdir -p "$dir/$(dirname "$f")"; echo '* @a' > "$dir/$f"; done
    git -C "$dir" add -A
    git -C "$dir" commit -q -m co
    git -C "$dir" update-ref refs/remotes/origin/main HEAD
}
R3="$TMPHOME/co3"; mkco "$R3" .github/CODEOWNERS CODEOWNERS docs/CODEOWNERS
RD="$TMPHOME/codocs"; mkco "$RD" docs/CODEOWNERS .gitlab/CODEOWNERS
RW="$TMPHOME/cowt"; mkco "$RW"
mkdir -p "$RW/docs"; echo '* @a' > "$RW/docs/CODEOWNERS"
RN="$TMPHOME/conone"; mkco "$RN"
assert_eq "github order .github first" ".github/CODEOWNERS" "$(co_git "$R3" github origin/main)"
assert_eq "gitlab order root first" "CODEOWNERS" "$(co_git "$R3" gitlab origin/main)"
assert_eq "gitlab order docs before .gitlab" "docs/CODEOWNERS" "$(co_git "$RD" gitlab origin/main)"
assert_eq "github skips absent .github" "docs/CODEOWNERS" "$(co_git "$RD" github origin/main)"
rc=0; err=$(co_git "$RW" github origin/main 2>&1 >/dev/null) || rc=$?
assert_eq "worktree only -> missing" 1 "$rc"; assert_contains "worktree only flagged" worktree_only "$err"
rc=0; out=$(co_git "$RN" github origin/main 2>/dev/null) || rc=$?
assert_eq "none -> exit 1" 1 "$rc"; assert_eq "none -> empty output" "" "$out"
rc=0; err=$(co_git "$RN" github origin/main 2>&1 >/dev/null) || rc=$?
assert_eq "none, nothing in worktree: no flag" "" "$err"
PC_ERRORS="$TMPHOME/co-errors.jsonl"; : > "$PC_ERRORS"; export PC_ERRORS
cp "$SCRIPT_DIR/fixtures/pr-context/glab-file.json" "$FIX/glab-file-CODEOWNERS.json"
: > "$ARGV_LOG"
assert_eq "api locate" "CODEOWNERS" "$(co_api gitlab.example.com group/project main)"
assert_contains "api path url-encoded" "projects/group%2Fproject/repository/files/CODEOWNERS?ref=main" "$(cat "$ARGV_LOG")"
rm -f "$FIX/glab-file-CODEOWNERS.json"
: > "$ARGV_LOG"
: > "$PC_ERRORS"
rc=0; out=$(co_api gitlab.example.com group/project main) || rc=$?
assert_eq "api all 404 -> exit 1" 1 "$rc"; assert_eq "api all 404 -> empty" "" "$out"
assert_eq "api 404 is not an error row" 0 "$(wc -l < "$PC_ERRORS" | tr -d ' ')"
assert_contains "api tried .gitlab location" ".gitlab%2FCODEOWNERS" "$(cat "$ARGV_LOG")"
cp "$SCRIPT_DIR/fixtures/pr-context/glab-file.json" "$FIX/glab-file-docs_CODEOWNERS.json"
: > "$PC_ERRORS"
assert_eq "api root 404 then docs found" "docs/CODEOWNERS" "$(co_api gitlab.example.com group/project main)"
assert_eq "api root 404 leaves no error row" 0 "$(wc -l < "$PC_ERRORS" | tr -d ' ')"
touch "$FIX/fail-file"
rc=0; out=$(co_api gitlab.example.com group/project main) || rc=$?
assert_eq "api non-404 failure is not 'missing'" 2 "$rc"; assert_eq "api non-404 failure has no path" "" "$out"
assert_contains "api non-404 failure recorded" "HTTP 500" "$(cat "$PC_ERRORS")"
rm -f "$FIX/fail-file" "$FIX/glab-file-docs_CODEOWNERS.json"
unset PC_ERRORS
assert_eq "crlf file parses" '["@alice"]' "$(printf '*.go @alice\r\n' | pc_codeowners_parse github | jq -c '.entries[0].owners')"
assert_eq "full-line comment skipped" 0 "$(printf '# c\n' | pc_codeowners_parse github | jq '.entries|length')"
assert_eq "github trailing comment stripped" '["@a"]' "$(printf '*.js @a # note\n' | pc_codeowners_parse github | jq -c '.entries[0].owners')"
assert_eq "gitlab inline owner parsed" '["@a","@b"]' "$(printf '*.js @a # @b\n' | pc_codeowners_parse gitlab | jq -c '.entries[0].owners')"
assert_eq "gitlab inline non-owner invalid" "not an owner token" "$(printf '*.js @a # note\n' | pc_codeowners_parse gitlab | jq -r '.invalid_lines[0].reason')"
assert_eq "section header parsed" '{"name":"Docs","optional":true,"approvals":2,"defaults":["@d"]}' "$(printf '^[Docs][2] @d\ndocs/\n' | pc_codeowners_parse gitlab | jq -c '.sections[1]|{name,optional,approvals,defaults}')"
assert_eq "implicit section first" "Code Owners" "$(printf '[A]\n' | pc_codeowners_parse gitlab | jq -r '.sections[0].name')"
assert_eq "repeated section merges case-insensitively" 2 "$(printf '[A] @x\n[a]\n' | pc_codeowners_parse gitlab | jq '.sections|length')"
assert_eq "repeated section keeps defaults" '["@x"]' "$(printf '[A] @x\n[a]\nz/\n' | pc_codeowners_parse gitlab | jq -c '.entries[0].owners')"
assert_eq "repeated section: required wins over optional" false "$(printf '^[A]\n[a]\n' | pc_codeowners_parse gitlab | jq '.sections[1].optional')"
assert_eq "repeated section: optional when all optional" true "$(printf '^[A]\n^[a]\n' | pc_codeowners_parse gitlab | jq '.sections[1].optional')"
assert_eq "repeated section entries share one name" '["A","A"]' "$(printf '[A]\nx/ @x\n[a]\ny/ @y\n' | pc_codeowners_parse gitlab | jq -c '[.entries[].section]')"
assert_eq "github section header invalid" "sections are not supported on GitHub" "$(printf '[A]\n*.go @a\n' | pc_codeowners_parse github | jq -r '.invalid_lines[0].reason')"
assert_eq "github section header leaves entry unsectioned" "Code Owners" "$(printf '[A]\n*.go @a\n' | pc_codeowners_parse github | jq -r '.entries[0].section')"
assert_eq "github no-owner entry kept" '[]' "$(printf '/apps/ @a\n/apps/github\n' | pc_codeowners_parse github | jq -c '.entries[1].owners')"
assert_eq "gitlab no-owner entry invalid" "no owners and no section default" "$(printf 'x/\n' | pc_codeowners_parse gitlab | jq -r '.invalid_lines[0].reason')"
assert_eq "gitlab no-owner entry takes defaults" '["@d"]' "$(printf '[D] @d\nx/\n' | pc_codeowners_parse gitlab | jq -c '.entries[0].owners')"
assert_eq "gitlab exclusion entry" true "$(printf '[I] @i\n!infra/vendor/\n' | pc_codeowners_parse gitlab | jq '.entries[0].exclusion')"
assert_eq "non-exclusion entry" false "$(printf '*.go @a\n' | pc_codeowners_parse gitlab | jq '.entries[0].exclusion')"
assert_eq "github bracket pattern invalid" "unsupported on GitHub" "$(printf '*.[ch] @a\n' | pc_codeowners_parse github | jq -r '.invalid_lines[0].reason')"
assert_eq "github backslash pattern invalid" "unsupported on GitHub" "$(printf 'a\\ b @a\n' | pc_codeowners_parse github | jq -r '.invalid_lines[0].reason')"
assert_eq "github negation invalid" "unsupported on GitHub" "$(printf '!x @a\n' | pc_codeowners_parse github | jq -r '.invalid_lines[0].reason')"
assert_eq "invalid line number and text" '{"line":2,"text":"x/","reason":"no owners and no section default"}' "$(printf '*.go @a\nx/\n' | pc_codeowners_parse gitlab | jq -c '.invalid_lines[0]')"
assert_eq "gitlab escaped space pattern" 'a\ b' "$(printf 'a\\ b @a\n' | pc_codeowners_parse gitlab | jq -r '.entries[0].pattern')"
GLOBDIR="$TMPHOME/globdir"; mkdir "$GLOBDIR"; : > "$GLOBDIR/a.go"; : > "$GLOBDIR/b.go"
assert_eq "glob: pattern * not expanded" '{"pattern":"*","owners":["@b"]}' "$(cd "$GLOBDIR" && printf '* @b\n' | pc_codeowners_parse github | jq -c '.entries[0]|{pattern,owners}')"
assert_eq "glob: *.go not expanded (gitlab)" '{"pattern":"*.go","owners":["@a"]}' "$(cd "$GLOBDIR" && printf '*.go @a\n' | pc_codeowners_parse gitlab | jq -c '.entries[0]|{pattern,owners}')"
assert_eq "glob: section defaults not expanded" '["@d"]' "$(cd "$GLOBDIR" && printf '[S] @d\n*.go\n' | pc_codeowners_parse gitlab | jq -c '.entries[0].owners')"
pc_codeowners_parse github </dev/null >/dev/null
case "$-" in *f*) noglob_after=on ;; *) noglob_after=off ;; esac
assert_eq "noglob restored after parse" off "$noglob_after"
echo "matcher"
mt() {
    local forge="$1" co="$2" changed="$3" pj cf out
    pj=$(mktemp "$TMPHOME/mt-parsed.XXXXXX"); cf=$(mktemp "$TMPHOME/mt-changed.XXXXXX")
    printf '%s\n' "$co" | pc_codeowners_parse "$forge" > "$pj"
    printf '%s\n' "$changed" > "$cf"
    out=$(pc_codeowners_match "$forge" "$pj" "$cf")
    rm -f "$pj" "$cf"
    printf '%s\n' "$out"
}
files=$'docs/a.md\nsrc/x/y.go\ndocs/my file.md\ninfra/vendor/x.tf\ninfra/main.tf'
assert_eq "docs/ matches" $'docs/a.md\ndocs/my file.md' "$(printf '%s\n' "$files" | pc_match_pattern 'docs/')"
assert_eq "path with space matches" "docs/my file.md" "$(printf 'docs/my file.md\n' | pc_match_pattern '*.md')"
assert_eq "non-ascii path round-trips" $'docs/caf\xc3\xa9.md' "$(printf 'docs/caf\xc3\xa9.md\n' | pc_match_pattern '*.md')"
assert_eq "anchored" "" "$(printf 'src/docs/a.md\n' | pc_match_pattern '/docs/')"
assert_eq "double-star matches deep" $'src/x/README.md\nsrc/a/b/c.md' "$(printf 'src/x/README.md\nsrc/a/b/c.md\nsrc/x/y.go\nlib/x.md\n' | pc_match_pattern 'src/**/*.md')"
assert_eq "double-star leading" $'src/x/README.md\nREADME.md' "$(printf 'src/x/README.md\nREADME.md\nsrc/x/y.go\n' | pc_match_pattern '**/README.md')"
assert_eq "pattern with glob chars not expanded by shell" "b.go" "$(cd "$GLOBDIR" && printf 'b.go\nz.txt\n' | pc_match_pattern '*.go')"
assert_eq "case-sensitive: same case matches" "README.md" "$(printf 'README.md\n' | pc_match_pattern 'README.md')"
# discriminating only on case-insensitive hosts (macOS default); passes trivially elsewhere
assert_eq "case-sensitive: other case does not match" "" "$(printf 'readme.md\n' | pc_match_pattern 'README.md')"
assert_eq "empty input yields nothing" "" "$(printf '' | pc_match_pattern '*.go')"
assert_eq "pattern rewritten per call" "" "$(printf 'a.go\n' | pc_match_pattern '*.go' >/dev/null; printf 'a.go\n' | pc_match_pattern '*.md')"
nested=$'docs/a.md\ndocs/sub/deep.md\nsrc/x.md'
assert_eq "dir/* matches direct child only" "docs/a.md" "$(printf '%s\n' "$nested" | pc_match_pattern 'docs/*')"
assert_eq "dir/*.md matches direct child only" "docs/a.md" "$(printf '%s\n' "$nested" | pc_match_pattern 'docs/*.md')"
assert_eq "/dir/* matches direct child only" "docs/a.md" "$(printf '%s\n' "$nested" | pc_match_pattern '/docs/*')"
assert_eq "dir/a* skips a matching subdirectory" "docs/a.md" "$(printf 'docs/a.md\ndocs/abc/x.md\n' | pc_match_pattern 'docs/a*')"
assert_eq "dir/**/*.md still matches nested" $'docs/a.md\ndocs/sub/deep.md' "$(printf '%s\n' "$nested" | pc_match_pattern 'docs/**/*.md')"
assert_eq "*.md still matches at any depth" $'docs/a.md\ndocs/sub/deep.md\nsrc/x.md' "$(printf '%s\n' "$nested" | pc_match_pattern '*.md')"
assert_eq "dir/ still matches nested" $'docs/a.md\ndocs/sub/deep.md' "$(printf '%s\n' "$nested" | pc_match_pattern 'docs/')"
assert_eq "dir/sub still matches its contents" "docs/sub/deep.md" "$(printf '%s\n' "$nested" | pc_match_pattern 'docs/sub')"
assert_eq "last match wins" '["@second"]' "$(mt github $'*.go @first\nsrc/ @second' 'src/x/y.go' | jq -c '.[0].owners')"
assert_eq "last match wins: winning pattern" 'src/' "$(mt github $'*.go @first\nsrc/ @second' 'src/x/y.go' | jq -r '.[0].pattern')"
assert_eq "row shape" '{"file":"src/x/y.go","section":"Code Owners","pattern":"*.go","line":1,"owners":["@first"],"excluded":false}' "$(mt github '*.go @first' 'src/x/y.go' | jq -c '.[0]')"
assert_eq "no match, no row" 0 "$(mt github '*.go @a' 'README.md' | jq 'length')"
assert_eq "union across sections" 2 "$(mt gitlab $'[A] @a\ndocs/\n[B] @b\ndocs/' 'docs/a.md' | jq 'length')"
assert_eq "sections keep their own winner" '["A","B"]' "$(mt gitlab $'[A] @a\ndocs/\n[B] @b\ndocs/' 'docs/a.md' | jq -c '[.[].section]')"
assert_eq "section default applied" '["@d"]' "$(mt gitlab $'[D] @d\ndocs/' 'docs/a.md' | jq -c '.[0].owners')"
ex=$'[I] @i\ninfra/\n!infra/vendor/'
assert_eq "exclusion wins in order" true "$(mt gitlab "$ex" $'infra/vendor/x.tf\ninfra/main.tf' | jq '.[]|select(.file=="infra/vendor/x.tf").excluded')"
assert_eq "excluded row has no owners" '[]' "$(mt gitlab "$ex" $'infra/vendor/x.tf\ninfra/main.tf' | jq -c '.[]|select(.file=="infra/vendor/x.tf").owners')"
assert_eq "exclusion cannot be re-included" true "$(mt gitlab "$ex"$'\ninfra/vendor/ @again' $'infra/vendor/x.tf\ninfra/main.tf' | jq '.[]|select(.file=="infra/vendor/x.tf").excluded')"
assert_eq "excluded file keeps no new owners" '[]' "$(mt gitlab "$ex"$'\ninfra/vendor/ @again' $'infra/vendor/x.tf\ninfra/main.tf' | jq -c '.[]|select(.file=="infra/vendor/x.tf").owners')"
assert_eq "excluded sibling still owned" '["@i"]' "$(mt gitlab "$ex" $'infra/vendor/x.tf\ninfra/main.tf' | jq -c '.[]|select(.file=="infra/main.tf").owners')"
assert_eq "entry after exclusion cannot replace it" true "$(mt gitlab $'[I] @i\n!infra/vendor/\ninfra/ @late' 'infra/vendor/x.tf' | jq '.[0].excluded')"
assert_eq "github no-owner clears" '[]' "$(mt github $'/apps/ @a\n/apps/github' 'apps/github/x' | jq -c '.[0].owners')"
assert_eq "github no-owner is a winner, not excluded" false "$(mt github $'/apps/ @a\n/apps/github' 'apps/github/x' | jq '.[0].excluded')"
assert_eq "deleted file still matched" 1 "$(mt github '*.go @a' 'gone/deleted.go' | jq 'length')"
assert_eq "spaced path in rows" '["docs/my file.md"]' "$(mt github 'docs/ @a' 'docs/my file.md' | jq -c '[.[].file]')"
assert_eq "gitlab escaped-space pattern matches" '["a b/x.md"]' "$(mt gitlab 'a\ b/ @a' 'a b/x.md' | jq -c '[.[].file]')"
assert_eq "empty changed list" '[]' "$(mt github '*.go @a' '' | jq -c .)"
rm -rf "${PC_SCRATCH:-}"
echo "tokens"
PC_ERRORS="$TMPHOME/tok-errors.jsonl"; : > "$PC_ERRORS"; export PC_ERRORS
PC_SCRATCH=""; pc_scratch_init
mkmembers() { printf '[{"username":"alice","access_level":50},{"username":"bob","access_level":40},{"username":"carol","access_level":40},{"username":"dan","access_level":30},{"username":"erin","access_level":20}]\n' > "$FIX/glab-members-p1.json"; rm -f "$FIX/glab-members-p2.json" "$PC_SCRATCH/members" "$PC_SCRATCH/members.json" "$PC_SCRATCH/members.failed"; }
mkmembers
GLH=gitlab.example.com; GLP=group/project
assert_eq "role token" role "$(pc_classify_token gitlab @@maintainer)"
assert_eq "plural role token" role "$(pc_classify_token gitlab @@maintainers)"
assert_eq "group token" group "$(pc_classify_token gitlab @group/sub)"
assert_eq "team token" team "$(pc_classify_token github @org/team)"
assert_eq "email token" email "$(pc_classify_token github sec@example.com)"
assert_eq "bot token" bot "$(pc_classify_token github '@dependabot[bot]')"
assert_eq "user token" user "$(pc_classify_token gitlab @alice)"
assert_eq "role maintainers >= 40" $'alice\nbob\ncarol' "$(pc_expand_role $GLH $GLP maintainers)"
assert_eq "role maintainer singular" $'alice\nbob\ncarol' "$(pc_expand_role $GLH $GLP maintainer)"
assert_eq "role owners >= 50" alice "$(pc_expand_role $GLH $GLP owners)"
assert_eq "role owner singular" alice "$(pc_expand_role $GLH $GLP owner)"
assert_eq "role developers >= 30" $'alice\nbob\ncarol\ndan' "$(pc_expand_role $GLH $GLP developers)"
assert_eq "role developer singular" $'alice\nbob\ncarol\ndan' "$(pc_expand_role $GLH $GLP developer)"
assert_eq "role excludes below threshold" 0 "$(pc_expand_role $GLH $GLP developers | grep -c '^erin$')"
assert_eq "unknown role returns 2" 2 "$(pc_expand_role $GLH $GLP reporter >/dev/null 2>&1; echo $?)"
: > "$ARGV_LOG"; rm -f "$PC_SCRATCH/members.json"
pc_expand_role $GLH $GLP owners >/dev/null
assert_contains "project path url-encoded" "projects/group%2Fproject/members/all?per_page=100&page=1" "$(cat "$ARGV_LOG")"
cp "$SCRIPT_DIR/fixtures/pr-context/glab-members-p1.json" "$FIX/glab-group-p1.json"
echo '[{"username":"zoe","access_level":30}]' > "$FIX/glab-group-p2.json"
: > "$ARGV_LOG"
assert_eq "group pages past 100" 101 "$(pc_expand_group $GLH $GLP group/sub | wc -l | tr -d ' ')"
assert_contains "group path url-encoded" "groups/group%2Fsub/members/all?per_page=100&page=2" "$(cat "$ARGV_LOG")"
echo '[{"username":"zoe","access_level":30}]' > "$FIX/glab-group-p1.json"
assert_eq "short group page stops paging" zoe "$(pc_expand_group $GLH $GLP group/sub)"
touch "$FIX/fail-group"
rc=0; pc_expand_group $GLH $GLP group/sub >/dev/null || rc=$?
assert_eq "group expansion failure returns non-zero" 1 "$rc"
rm -f "$FIX/fail-group"
assert_eq "gitlab eligible" eligible "$(pc_eligibility gitlab $GLH $GLP bob)"
assert_eq "gitlab eligible ignoring case" eligible "$(pc_eligibility gitlab $GLH $GLP BOB)"
assert_eq "gitlab ineligible" ineligible "$(pc_eligibility gitlab $GLH $GLP zed)"
: > "$ARGV_LOG"
pc_eligibility gitlab $GLH $GLP alice >/dev/null; pc_eligibility gitlab $GLH $GLP dan >/dev/null
assert_eq "members cached across calls" 0 "$(grep -c members/all "$ARGV_LOG")"
rm -f "$PC_SCRATCH/members" "$PC_SCRATCH/members.json" "$PC_SCRATCH/members.failed"; touch "$FIX/fail-members"
assert_eq "gitlab unknown on members failure" unknown "$(pc_eligibility gitlab $GLH $GLP bob)"
rm -f "$FIX/fail-members"
printf 'alice\n' > "$FIX/gh-collaborators.txt"
assert_eq "github login case-insensitive" eligible "$(pc_eligibility github github.com o/r Alice)"
: > "$PC_ERRORS"
assert_eq "github ineligible on 404" ineligible "$(pc_eligibility github github.com o/r bob)"
assert_eq "github 404 leaves no error row" 0 "$(wc -l < "$PC_ERRORS" | tr -d ' ')"
touch "$FIX/fail-collab"
assert_eq "github unknown on tls" unknown "$(pc_eligibility github github.com o/r bob)"
assert_contains "github unknown records error row" "x509" "$(cat "$PC_ERRORS")"
rm -f "$FIX/fail-collab"
rv() {
    local forge="$1" me="$2" owners="$3" mf
    mf=$(mktemp "$TMPHOME/rv.XXXXXX")
    jq -nc --argjson o "$owners" '[{file:"f",section:"Code Owners",pattern:"*",line:1,owners:$o,excluded:false}]' > "$mf"
    pc_reviewers_from_matches "$forge" "$([[ $forge == github ]] && echo github.com || echo $GLH)" "$([[ $forge == github ]] && echo o/r || echo $GLP)" "$me" "$mf"
    rm -f "$mf"
}
printf 'alice\nalicia\nbob\n' > "$FIX/gh-collaborators.txt"
assert_eq "author removed ignoring case" '[]' "$(rv github alice '["@Alice"]' | jq -c '[.reviewers[].login]')"
assert_eq "different login not removed" '["alicia"]' "$(rv github alice '["@alicia"]' | jq -c '[.reviewers[].login]')"
assert_eq "author removed from list" '["bob"]' "$(rv github alice '["@alice","@bob"]' | jq -c '[.reviewers[].login]')"
assert_eq "user row shape" '{"login":"bob","kind":"user","eligibility":"eligible","sources":[{"kind":"codeowners","section":"Code Owners","pattern":"*","token":"@bob"}]}' "$(rv github alice '["@bob"]' | jq -c '.reviewers[0]')"
mkmembers
assert_eq "expanded count" 2 "$(rv gitlab alice '["@@maintainer"]' | jq '.reviewers[0].sources[0].expanded')"
assert_eq "expanded logins" '["bob","carol"]' "$(rv gitlab alice '["@@maintainer"]' | jq -c '[.reviewers[].login]')"
assert_eq "expanded members eligible" '["eligible","eligible"]' "$(rv gitlab alice '["@@maintainer"]' | jq -c '[.reviewers[].eligibility]')"
assert_eq "sources merge per login" '["@@maintainer","@bob"]' "$(rv gitlab alice '["@@maintainer","@bob"]' | jq -c '.reviewers[]|select(.login=="bob")|[.sources[].token]|sort')"
assert_eq "one row per login" 2 "$(rv gitlab alice '["@@maintainer","@bob"]' | jq '.reviewers|length')"
assert_eq "team passthrough" '{"kind":"team","eligibility":"team"}' "$(rv github alice '["@org/team"]' | jq -c '.reviewers[0]|{kind,eligibility}')"
assert_eq "team not blocked" false "$(rv github alice '["@org/team"]' | jq '.blocked')"
assert_eq "email unresolved" "email owners cannot be requested as reviewers" "$(rv github alice '["sec@example.com"]' | jq -r '.unresolved[0].reason')"
assert_eq "bot unresolved" "bot accounts cannot be requested as reviewers" "$(rv github alice '["@dependabot[bot]"]' | jq -r '.unresolved[0].reason')"
assert_eq "unknown role unresolved" "unknown role" "$(rv gitlab alice '["@@reporter"]' | jq -r '.unresolved[0].reason')"
assert_eq "unresolved token kept" "@@reporter" "$(rv gitlab alice '["@@reporter"]' | jq -r '.unresolved[0].token')"
assert_eq "unresolved does not block" false "$(rv gitlab alice '["@@reporter"]' | jq '.blocked')"
touch "$FIX/fail-collab"
assert_eq "unknown eligibility blocks" true "$(rv github alice '["@bob"]' | jq '.blocked')"
assert_eq "unknown eligibility reported" unknown "$(rv github alice '["@bob"]' | jq -r '.reviewers[0].eligibility')"
rm -f "$FIX/fail-collab"
touch "$FIX/fail-group"
assert_eq "expansion failure blocks" true "$(rv gitlab alice '["@group/sub"]' | jq '.blocked')"
assert_eq "expansion failure unresolved" "@group/sub" "$(rv gitlab alice '["@group/sub"]' | jq -r '.unresolved[0].token')"
rm -f "$FIX/fail-group"
assert_eq "no failure not blocked" false "$(rv github alice '["@bob"]' | jq '.blocked')"
assert_eq "excluded rows contribute nothing" '[]' "$(mf=$(mktemp "$TMPHOME/rv.XXXXXX"); echo '[{"file":"f","section":"S","pattern":"*","line":1,"owners":[],"excluded":true}]' > "$mf"; pc_reviewers_from_matches github github.com o/r alice "$mf" | jq -c '.reviewers')"
assert_eq "user@host is an email" email "$(pc_classify_token github user@host)"
assert_eq "@user@host is an email" email "$(pc_classify_token gitlab @user@host)"
: > "$ARGV_LOG"
assert_eq "github role unresolved" "roles are not supported on GitHub" "$(rv github alice '["@@maintainer"]' | jq -r '.unresolved[0].reason')"
assert_eq "github role makes no glab call" 0 "$(grep -c '^glab ' "$ARGV_LOG")"
assert_eq "github role does not block" false "$(rv github alice '["@@maintainer"]' | jq '.blocked')"
echo '[]' > "$FIX/glab-group-p1.json"
assert_eq "empty group unresolved" "expansion returned no members" "$(rv gitlab alice '["@group/sub"]' | jq -r '.unresolved[0].reason')"
assert_eq "empty group does not block" false "$(rv gitlab alice '["@group/sub"]' | jq '.blocked')"
echo '[{"username":"alice","access_level":30}]' > "$FIX/glab-group-p1.json"
assert_eq "author-only group is not unresolved" '{"r":[],"u":[]}' "$(rv gitlab alice '["@group/sub"]' | jq -c '{r:.reviewers,u:.unresolved}')"
echo '[{"username":"zoe","access_level":30}]' > "$FIX/glab-group-p1.json"
assert_eq "non-empty group has no unresolved (negative control)" '[]' "$(rv gitlab alice '["@group/sub"]' | jq -c '.unresolved')"
echo "history"
: > "$PC_ERRORS"
cp "$SCRIPT_DIR/fixtures/pr-context/glab-mrs.json" "$FIX/glab-mrs.json"
: > "$ARGV_LOG"
hist=$(pc_history gitlab $GLH $GLP alice)
assert_contains "gitlab uses merged_at" "order_by=merged_at&sort=desc" "$(cat "$ARGV_LOG")"
assert_contains "gitlab project is url-encoded" "projects/group%2Fproject/merge_requests?state=merged" "$(cat "$ARGV_LOG")"
assert_contains "gitlab history scoped with -R" "api -R $GLH/$GLP" "$(cat "$ARGV_LOG")"
assert_eq "sampled is the item count" 11 "$(jq .sampled <<<"$hist")"
assert_eq "state is merged" merged "$(jq -r .state <<<"$hist")"
assert_eq "threshold for 11 is ceil" 6 "$(jq .threshold <<<"$hist")"
assert_eq "top candidate ties broken by login" '{"login":"GitLabDuo","count":11,"suggested":true}' "$(jq -c '.candidates[0]' <<<"$hist")"
assert_eq "candidates sorted by count then login" '["GitLabDuo","erin","user73","bob"]' "$(jq -c '[.candidates[:4][].login]' <<<"$hist")"
assert_eq "count below threshold not suggested" false "$(jq '.candidates[]|select(.login=="frank").suggested' <<<"$hist")"
assert_eq "author alice absent from counts" 0 "$(jq '[.candidates[]|select(.login=="alice")]|length' <<<"$hist")"
assert_eq "duo kept on gitlab" GitLabDuo "$(jq -r '.candidates[]|select(.login=="GitLabDuo").login' <<<"$hist")"
assert_eq "author excluded" 0 "$(pc_history gitlab $GLH $GLP erin | jq '[.candidates[]|select(.login=="erin")]|length')"
assert_eq "author excluded ignoring case" 0 "$(pc_history gitlab $GLH $GLP ERIN | jq '[.candidates[]|select(.login=="erin")]|length')"
assert_eq "other reviewers kept when author excluded" bob "$(pc_history gitlab $GLH $GLP erin | jq -r '.candidates[]|select(.login=="bob").login')"
jq '(. + .)[:20]' "$FIX/glab-mrs.json" > "$FIX/glab-mrs-20.json"
cp "$FIX/glab-mrs-20.json" "$FIX/glab-mrs.json"
assert_eq "sampled 20" 20 "$(pc_history gitlab $GLH $GLP alice | jq .sampled)"
assert_eq "threshold even" 10 "$(pc_history gitlab $GLH $GLP alice | jq .threshold)"
jq -nc '[{reviewers:[{username:"carol"},{username:"dan"}]},{reviewers:[{username:"carol"},{username:"dan"}]},{reviewers:[{username:"carol"},{username:"carol"}]},{reviewers:[{username:"zed"}]},{reviewers:[{username:"yan"}]}]' > "$FIX/glab-mrs-odd.json"
cp "$FIX/glab-mrs-odd.json" "$FIX/glab-mrs.json"
odd=$(pc_history gitlab $GLH $GLP alice)
assert_eq "threshold odd is ceil" 3 "$(jq .threshold <<<"$odd")"
assert_eq "exactly threshold suggested" true "$(jq '.candidates[]|select(.login=="carol").suggested' <<<"$odd")"
assert_eq "below threshold not suggested" false "$(jq '.candidates[]|select(.login=="dan").suggested' <<<"$odd")"
assert_eq "duplicate reviewer on one MR counts once" 3 "$(jq '.candidates[]|select(.login=="carol").count' <<<"$odd")"
assert_eq "ties sorted by login" '["carol","dan","yan","zed"]' "$(jq -c '[.candidates[].login]' <<<"$odd")"
assert_eq "author carol excluded" 0 "$(pc_history gitlab $GLH $GLP carol | jq '[.candidates[]|select(.login=="carol")]|length')"
echo '[]' > "$FIX/glab-mrs.json"
assert_eq "empty sample" '{"sampled":0,"state":"merged","threshold":0,"candidates":[]}' "$(pc_history gitlab $GLH $GLP alice | jq -c .)"
cat > "$FIX/gh-pr-list.json" <<'JSON'
[{"number":1,"reviews":[{"author":{"login":"carol"},"state":"APPROVED"},{"author":{"login":"github-actions[bot]"},"state":"COMMENTED"},{"author":{"login":"carol"},"state":"COMMENTED"}]},
 {"number":2,"reviews":[{"author":{"login":"carol"},"state":"APPROVED"},{"author":{"login":"dan"},"state":"APPROVED"},{"author":{"login":"github-actions[bot]"},"state":"COMMENTED"}]},
 {"number":3,"reviews":[{"author":{"login":"Alice"},"state":"APPROVED"},{"author":{"login":"github-actions[bot]"},"state":"COMMENTED"}]}]
JSON
: > "$ARGV_LOG"
gh_hist=$(pc_history github github.com o/r alice)
assert_contains "gh pr list scoped with -R" "pr list -R github.com/o/r" "$(cat "$ARGV_LOG")"
assert_contains "gh pr list asks for merged reviews" "--state merged --limit 20 --json reviews" "$(cat "$ARGV_LOG")"
assert_not_contains "no --hostname on pr list" "pr list --hostname" "$(cat "$ARGV_LOG")"
assert_eq "github bot excluded" 0 "$(jq '[.candidates[]|select(.login|endswith("[bot]"))]|length' <<<"$gh_hist")"
assert_eq "github candidates" '[{"login":"carol","count":2,"suggested":true},{"login":"dan","count":1,"suggested":false}]' "$(jq -c .candidates <<<"$gh_hist")"
assert_eq "github threshold" 2 "$(jq .threshold <<<"$gh_hist")"
assert_eq "github author excluded ignoring case" 0 "$(jq '[.candidates[]|select(.login=="Alice")]|length' <<<"$gh_hist")"
cp "$SCRIPT_DIR/fixtures/pr-context/gh-pr-list.json" "$FIX/gh-pr-list.json"
assert_eq "github captured payload without reviews" '{"sampled":'"$(jq length "$FIX/gh-pr-list.json")"',"candidates":[]}' "$(pc_history github github.com o/r alice | jq -c '{sampled,candidates}')"
: > "$PC_ERRORS"
touch "$FIX/fail-history"
rc=0; out=$(pc_history gitlab $GLH $GLP alice) || rc=$?
assert_eq "history failure returns 1" 1 "$rc"
assert_eq "history failure prints nothing" "" "$out"
assert_contains "history failure records error row" '"step":"history"' "$(cat "$PC_ERRORS")"
rc=0; out=$(pc_history github github.com o/r alice) || rc=$?
assert_eq "github history failure returns 1" 1 "$rc"
rm -f "$FIX/fail-history"
unset PC_ERRORS
echo "template"
# mktpl <dir> <file>... : files committed and exposed as origin/main; "name=text" sets content
mktpl() {
    local dir="$1"; shift
    local f name text
    mkrepo "$dir"
    echo base > "$dir/README.md"
    for f in "$@"; do
        name=${f%%=*}; text="tpl $name"
        [[ "$f" == *=* ]] && text=${f#*=}
        mkdir -p "$dir/$(dirname "$name")"
        printf '%b' "$text" > "$dir/$name"
    done
    git -C "$dir" add -A
    git -C "$dir" commit -q -m tpl
    git -C "$dir" update-ref refs/remotes/origin/main HEAD
}
TG="$TMPHOME/tplg"; mktpl "$TG" .github/PULL_REQUEST_TEMPLATE.md pull_request_template.md
TG2="$TMPHOME/tplg2"; mktpl "$TG2" pull_request_template.md docs/pull_request_template.md
TG3="$TMPHOME/tplg3"; mktpl "$TG3" docs/pull_request_template.md
TGA="$TMPHOME/tplga"; mktpl "$TGA" .github/PULL_REQUEST_TEMPLATE/b.md .github/PULL_REQUEST_TEMPLATE/a.md
TGU="$TMPHOME/tplgu"; mktpl "$TGU" .github/PULL_REQUEST_TEMPLATE/b.md .github/PULL_REQUEST_TEMPLATE/é.md
TGO="$TMPHOME/tplgo"; mktpl "$TGO" .github/pull_request_template/only.md
TL="$TMPHOME/tpll"; mktpl "$TL" .gitlab/merge_request_templates/Default.md .gitlab/merge_request_templates/Hotfix.md
TLO="$TMPHOME/tpllo"; mktpl "$TLO" .gitlab/merge_request_templates/Hotfix.md
TLC="$TMPHOME/tpllc"; mktpl "$TLC" .gitlab/merge_request_templates/Hotfix.md .gitlab/merge_request_templates/Bug.md
TLL="$TMPHOME/tplll"; mktpl "$TLL" .gitlab/merge_request_templates/default.md
TM="$TMPHOME/tplm"; mktpl "$TM"
TW="$TMPHOME/tplw"; mktpl "$TW"; mkdir -p "$TW/.github"; echo x > "$TW/.github/pull_request_template.md"
TQ="$TMPHOME/tplq"; mktpl "$TQ" ".github/pull_request_template.md=Title\r\n/label ~x\r\n  /assign me\n/reviewer @b\n/assigned_things stay\nbody\n"
assert_eq "github .github first (case-insensitive)" ".github/PULL_REQUEST_TEMPLATE.md" "$(tpl_git github "$TG" origin/main | jq -r .path)"
assert_eq "github root before docs" "pull_request_template.md" "$(tpl_git github "$TG2" origin/main | jq -r .path)"
assert_eq "github docs last" "docs/pull_request_template.md" "$(tpl_git github "$TG3" origin/main | jq -r .path)"
assert_eq "github default status ok" ok "$(tpl_git github "$TG" origin/main | jq -r .status)"
assert_eq "github default body" "tpl .github/PULL_REQUEST_TEMPLATE.md" "$(tpl_git github "$TG" origin/main | jq -r .body)"
assert_eq "ref echoes base_ref" origin/main "$(tpl_git github "$TG" origin/main | jq -r .ref)"
assert_eq "github two alternatives -> choose" choose "$(tpl_git github "$TGA" origin/main | jq -r .status)"
assert_eq "choose has null body" null "$(tpl_git github "$TGA" origin/main | jq .body)"
assert_eq "choose has null path" null "$(tpl_git github "$TGA" origin/main | jq .path)"
assert_eq "alternatives sorted" '[".github/PULL_REQUEST_TEMPLATE/a.md",".github/PULL_REQUEST_TEMPLATE/b.md"]' "$(tpl_git github "$TGA" origin/main | jq -c .alternatives)"
assert_eq "non-ASCII alternative -> choose" choose "$(tpl_git github "$TGU" origin/main | jq -r .status)"
assert_eq "non-ASCII alternative listed unquoted" ".github/PULL_REQUEST_TEMPLATE/é.md" "$(tpl_git github "$TGU" origin/main | jq -r '.alternatives[1]')"
assert_eq "github one alternative becomes path" ".github/pull_request_template/only.md" "$(tpl_git github "$TGO" origin/main | jq -r .path)"
assert_eq "github one alternative status ok" ok "$(tpl_git github "$TGO" origin/main | jq -r .status)"
assert_eq "one alternative listed" '[".github/pull_request_template/only.md"]' "$(tpl_git github "$TGO" origin/main | jq -c .alternatives)"
assert_eq "gitlab default" ".gitlab/merge_request_templates/Default.md" "$(tpl_git gitlab "$TL" origin/main | jq -r .path)"
assert_eq "gitlab alternatives exclude default" '[".gitlab/merge_request_templates/Hotfix.md"]' "$(tpl_git gitlab "$TL" origin/main | jq -c .alternatives)"
assert_eq "gitlab lowercase default found" ".gitlab/merge_request_templates/default.md" "$(tpl_git gitlab "$TLL" origin/main | jq -r .path)"
assert_eq "gitlab one alternative becomes path" ".gitlab/merge_request_templates/Hotfix.md" "$(tpl_git gitlab "$TLO" origin/main | jq -r .path)"
assert_eq "gitlab two alternatives -> choose" choose "$(tpl_git gitlab "$TLC" origin/main | jq -r .status)"
assert_eq "gitlab alternatives sorted" '[".gitlab/merge_request_templates/Bug.md",".gitlab/merge_request_templates/Hotfix.md"]' "$(tpl_git gitlab "$TLC" origin/main | jq -c .alternatives)"
assert_eq "missing" missing "$(tpl_git github "$TM" origin/main | jq -r .status)"
assert_eq "missing null body" null "$(tpl_git github "$TM" origin/main | jq .body)"
assert_eq "missing no alternatives" '[]' "$(tpl_git gitlab "$TM" origin/main | jq -c .alternatives)"
assert_eq "missing not worktree_only" false "$(tpl_git github "$TM" origin/main | jq .worktree_only)"
assert_eq "worktree only" true "$(tpl_git github "$TW" origin/main | jq .worktree_only)"
assert_eq "worktree only is missing" missing "$(tpl_git github "$TW" origin/main | jq -r .status)"
assert_eq "template found on base is not worktree_only" false "$(tpl_git github "$TG" origin/main | jq .worktree_only)"
tq=$(tpl_git github "$TQ" origin/main)
assert_eq "kept quick action" '["/label ~x","/assigned_things stay"]' "$(jq -c .quick_actions <<<"$tq")"
assert_eq "dropped quick action" '["  /assign me","/reviewer @b"]' "$(jq -c .quick_actions_dropped <<<"$tq")"
assert_not_contains "dropped removed from body" "/assign me" "$(jq -r .body <<<"$tq")"
assert_not_contains "reviewer removed from body" "/reviewer" "$(jq -r .body <<<"$tq")"
assert_contains "kept stays in body" "/label ~x" "$(jq -r .body <<<"$tq")"
assert_contains "similar command stays in body" "/assigned_things stay" "$(jq -r .body <<<"$tq")"
assert_eq "crs stripped from body" 0 "$(jq -r .body <<<"$tq" | grep -c $'\r')"
assert_eq "body text exact" $'Title\n/label ~x\n/assigned_things stay\nbody\nx' "$(jq -j .body <<<"$tq"; printf x)"
TLQ="$TMPHOME/tplq2"; mktpl "$TLQ" ".gitlab/merge_request_templates/Default.md=/assign a\n/reviewer b\n/assign_reviewer @a\n/unassign x\n/unassign_reviewer y\n/request_review z\n/reassign q\n/reassign_reviewer r\n/label ~k\n"
assert_eq "all eight dropped commands" 8 "$(tpl_git gitlab "$TLQ" origin/main | jq '.quick_actions_dropped|length')"
assert_eq "gitlab quick action kept" '["/label ~k"]' "$(tpl_git gitlab "$TLQ" origin/main | jq -c .quick_actions)"

echo "template api"
PC_ERRORS="$TMPHOME/tpl-errors.jsonl"; : > "$PC_ERRORS"; export PC_ERRORS
TD=.gitlab/merge_request_templates
mkfile() { jq -nc --arg c "$(printf '%b' "$2" | base64)" '{content: $c}' > "$FIX/glab-file-$1.json"; }
mkfile Default.md "Hi\n/assign me\n/label ~x\n"
printf '[{"name":"Default.md","type":"blob","path":"%s/Default.md"},{"name":"Hotfix.md","type":"blob","path":"%s/Hotfix.md"},{"name":"sub","type":"tree","path":"%s/sub"}]' "$TD" "$TD" "$TD" > "$FIX/glab-tree.json"
: > "$ARGV_LOG"
ta=$(tpl_api gitlab.example.com group/project main)
assert_eq "api default status" ok "$(jq -r .status <<<"$ta")"
assert_eq "api default path" "$TD/Default.md" "$(jq -r .path <<<"$ta")"
assert_eq "api ref" "api:group/project@main" "$(jq -r .ref <<<"$ta")"
assert_eq "api worktree_only false" false "$(jq .worktree_only <<<"$ta")"
assert_eq "api alternatives skip default and dirs" "[\"$TD/Hotfix.md\"]" "$(jq -c .alternatives <<<"$ta")"
assert_eq "api dropped" '["/assign me"]' "$(jq -c .quick_actions_dropped <<<"$ta")"
assert_eq "api kept" '["/label ~x"]' "$(jq -c .quick_actions <<<"$ta")"
assert_eq "api body" $'Hi\n/label ~x\nx' "$(jq -j .body <<<"$ta"; printf x)"
assert_contains "api default path encoded" "repository/files/.gitlab%2Fmerge_request_templates%2FDefault.md?ref=main" "$(cat "$ARGV_LOG")"
assert_contains "api tree listing" "repository/tree?path=.gitlab%2Fmerge_request_templates&ref=main&per_page=100" "$(cat "$ARGV_LOG")"
rm -f "$FIX/glab-file-Default.md.json"
mkfile Hotfix.md "Fix\n"
printf '[{"name":"Hotfix.md","type":"blob","path":"%s/Hotfix.md"}]' "$TD" > "$FIX/glab-tree.json"
ta=$(tpl_api gitlab.example.com group/project main)
assert_eq "api one alternative becomes path" "$TD/Hotfix.md" "$(jq -r .path <<<"$ta")"
assert_eq "api one alternative ok" ok "$(jq -r .status <<<"$ta")"
assert_eq "api one alternative body" "Fix" "$(jq -r .body <<<"$ta")"
printf '[{"name":"Hotfix.md","type":"blob","path":"%s/Hotfix.md"},{"name":"Bug.md","type":"blob","path":"%s/Bug.md"}]' "$TD" "$TD" > "$FIX/glab-tree.json"
ta=$(tpl_api gitlab.example.com group/project main)
assert_eq "api two alternatives -> choose" choose "$(jq -r .status <<<"$ta")"
assert_eq "api choose null body" null "$(jq .body <<<"$ta")"
assert_eq "api alternatives sorted" "[\"$TD/Bug.md\",\"$TD/Hotfix.md\"]" "$(jq -c .alternatives <<<"$ta")"
rm -f "$FIX/glab-tree.json" "$FIX/glab-file-Hotfix.md.json"
: > "$PC_ERRORS"
ta=$(tpl_api gitlab.example.com group/project main)
assert_eq "api missing" missing "$(jq -r .status <<<"$ta")"
assert_eq "api missing alternatives" '[]' "$(jq -c .alternatives <<<"$ta")"
assert_eq "api 404s leave no error row" 0 "$(wc -l < "$PC_ERRORS" | tr -d ' ')"
printf '[{"name":"Default.md","type":"blob","path":"%s/Default.md"}]' "$TD" > "$FIX/glab-tree.json"
touch "$FIX/fail-file"
rc=0; out=$(tpl_api gitlab.example.com group/project main) || rc=$?
assert_eq "api non-404 file failure returns 2" 2 "$rc"; assert_eq "api failure prints nothing" "" "$out"
assert_contains "api failure recorded" "HTTP 500" "$(cat "$PC_ERRORS")"
rm -f "$FIX/fail-file"
touch "$FIX/fail-tree"
rc=0; out=$(tpl_api gitlab.example.com group/project main) || rc=$?
assert_eq "api tree failure returns 2" 2 "$rc"
rm -f "$FIX/fail-tree"
printf '[{"name":"DEFAULT.md","type":"blob","path":"%s/DEFAULT.md"},{"name":"Hotfix.md","type":"blob","path":"%s/Hotfix.md"}]' "$TD" "$TD" > "$FIX/glab-tree.json"
mkfile DEFAULT.md "Upper\n"
ta=$(tpl_api gitlab.example.com group/project main)
assert_eq "api uppercase DEFAULT.md is the default" "$TD/DEFAULT.md" "$(jq -r .path <<<"$ta")"
assert_eq "api uppercase default status" ok "$(jq -r .status <<<"$ta")"
assert_eq "api uppercase default is not an alternative" "[\"$TD/Hotfix.md\"]" "$(jq -c .alternatives <<<"$ta")"
assert_eq "api uppercase default body" "Upper" "$(jq -r .body <<<"$ta")"
rm -f "$FIX/glab-tree.json" "$FIX/glab-file-DEFAULT.md.json"
unset PC_ERRORS

echo "large inputs"
PC_ERRORS="$TMPHOME/big-errors.jsonl"; : > "$PC_ERRORS"; export PC_ERRORS
BIG="$TMPHOME/big"; mkdir "$BIG"
awk 'BEGIN { for (i = 1; i <= 60000; i++) printf "src/generated/module/file-%010d.go\n", i }' > "$BIG/files"
echo '{"reviewers":[],"reviewers_source":"none"}' > "$BIG/ctx.json"
assert_eq "changed-file list is over 2 MB" 1 "$(( $(wc -c < "$BIG/files") > 2000000 ))"
doc=$(pc_document github github.com o/r /x main origin/main "" alice 1 "$BIG" feat)
assert_eq "large changed-file list gives a full document" 60000 "$(jq '.changed_files|length' <<<"$doc")"
assert_eq "large changed-file list keeps the context" none "$(jq -r .reviewers_source <<<"$doc")"
echo 'not json' > "$BIG/ctx.json"
doc=$(pc_document github github.com o/r /x main origin/main "" alice 1 "$BIG" feat)
assert_eq "document failure still emits the repo" '{"forge":"github","host":"github.com","path":"o/r","dir":"/x"}' "$(jq -c '.repo|{forge,host,path,dir}' <<<"$doc")"
assert_contains "document failure recorded" '"step":"document"' "$(jq -c .errors <<<"$doc")"
awk 'BEGIN { for (i = 1; i <= 30000; i++) printf "src/generated/module/file-%010d.go @owner\n", i }' > "$BIG/CODEOWNERS"
assert_eq "large CODEOWNERS parses every entry" 30000 "$(pc_codeowners_parse github < "$BIG/CODEOWNERS" | jq '.entries|length')"
unset PC_ERRORS

rm -rf "${PC_SCRATCH:-}"
unset PR_CONTEXT_LIB

echo
printf 'PASS=%d FAIL=%d\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
