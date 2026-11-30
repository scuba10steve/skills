#!/usr/bin/env bash
set -uo pipefail

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/self-retro-test.XXXXXX")"
trap 'rm -rf "$TMPROOT"' EXIT
export HOME="$TMPROOT/home"
export XDG_CONFIG_HOME="$TMPROOT/config"
export XDG_CACHE_HOME="$TMPROOT/cache"
mkdir -p "$HOME"

SCRIPT_DIR="$( cd "$(dirname "${BASH_SOURCE[0]}")" && pwd )"
SCRIPTS="$SCRIPT_DIR/../skills/self-retro/scripts"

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

assert_not_contains() {
    local label="$1" needle="$2" haystack="$3"
    if [[ "$haystack" != *"$needle"* ]]; then
        PASS=$((PASS + 1))
        printf '  ok  %s\n' "$label"
    else
        FAIL=$((FAIL + 1))
        printf '  FAIL %s\n    needle should not appear: %q\n    haystack: %q\n' "$label" "$needle" "$haystack"
    fi
}

slug_for() {
    local dir="$TMPROOT/repo-$RANDOM"
    mkdir -p "$dir"
    (cd "$dir" && git init -q && git remote add origin "$1" && bash "$SCRIPTS/project-slug.sh")
}

echo "project-slug.sh"
assert_eq "scp-style ssh"            "owner-repo"      "$(slug_for git@github.com:owner/repo.git)"
assert_eq "https with .git"          "owner-repo"      "$(slug_for https://github.com/owner/repo.git)"
assert_eq "nested group, no .git"    "group-sub-repo"  "$(slug_for https://user@gitlab.example.com/group/sub/repo)"
assert_eq "ssh URI with port"        "owner-repo"      "$(slug_for ssh://git@host:22/owner/repo.git)"
assert_eq "ssh URI without port"     "owner-repo"      "$(slug_for ssh://git@host/owner/repo.git)"
assert_eq "no owner segment"         "repo"            "$(slug_for https://host/repo.git)"
assert_eq "no remote: toplevel name" "bare-repo"       "$(cd "$TMPROOT" && mkdir bare-repo && cd bare-repo && git init -q && bash "$SCRIPTS/project-slug.sh")"
assert_eq "outside a repo"           "unknown"         "$(cd "$TMPROOT" && mkdir plain && cd plain && GIT_CEILING_DIRECTORIES="$TMPROOT" bash "$SCRIPTS/project-slug.sh")"

printf '\nTotal: %d pass, %d fail\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
