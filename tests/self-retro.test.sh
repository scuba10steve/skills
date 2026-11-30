#!/usr/bin/env bash
set -uo pipefail

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/self-retro-test.XXXXXX")"
TMPROOT="$(cd "$TMPROOT" && pwd)"
trap 'rm -rf "$TMPROOT"' EXIT
export TMPDIR="$TMPROOT/tmp"; mkdir -p "$TMPDIR"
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

fresh_reviews() {
    local d="$TMPROOT/reviews-$RANDOM"
    mkdir -p "$d/sessions"
    printf '%s\n' "$d"
}

session() {
    printf '# Self-Retro — main — test\n%s\n' "$3" > "$1/sessions/$2.md"
}

TODAY="$(date +%Y-%m-%d)"
CUR_WEEK="$(date +%G-W%V)"

echo "rollup.sh"
# closed period rolls through every tier in one run
R="$(fresh_reviews)"; session "$R" 2020-03-10-1200 "body-alpha"
out="$(REVIEWS_DIR="$R" bash "$SCRIPTS/rollup.sh")"
assert_eq "sessions line"   "sessions: 1 file rolled up into weeks/2020-W11.md" "$(printf '%s\n' "$out" | sed -n 1p)"
assert_eq "weeks line"      "weeks: 1 file rolled up into months/2020-03.md"    "$(printf '%s\n' "$out" | sed -n 2p)"
assert_eq "months line"     "months: 1 file rolled up into years/2020.md"       "$(printf '%s\n' "$out" | sed -n 3p)"
assert_eq "session removed" "0" "$(ls "$R/sessions" | wc -l | tr -d ' ')"
assert_eq "year header"     "# Rolled-up reviews — 2020" "$(head -1 "$R/years/2020.md")"
assert_eq "separator exact" "1" "$(grep -c "^# 2020-03-10-1200.md — rolled up $TODAY$" "$R/years/2020.md")"
assert_eq "body carried"    "1" "$(grep -c '^body-alpha$' "$R/years/2020.md")"

# second run is a no-op
sum1="$(cksum < "$R/years/2020.md")"
out2="$(REVIEWS_DIR="$R" bash "$SCRIPTS/rollup.sh")"
assert_eq "idempotent output" "sessions: no rollup needed
weeks: no rollup needed
months: no rollup needed" "$out2"
assert_eq "idempotent file" "$sum1" "$(cksum < "$R/years/2020.md")"

# appending to an existing year bucket keeps one header
session "$R" 2020-03-11-1200 "body-beta"
REVIEWS_DIR="$R" bash "$SCRIPTS/rollup.sh" >/dev/null
assert_eq "one year header" "1" "$(grep -c '^# Rolled-up reviews — 2020$' "$R/years/2020.md")"
assert_eq "both bodies"     "2" "$(grep -c '^body-' "$R/years/2020.md")"

# current week stays
R="$(fresh_reviews)"; session "$R" "$TODAY-1200" "now"
assert_eq "current stays" "sessions: no rollup needed" "$(REVIEWS_DIR="$R" bash "$SCRIPTS/rollup.sh" | sed -n 1p)"

# volume limit rolls the oldest
R="$(fresh_reviews)"; for t in 0900 1000 1100; do session "$R" "$TODAY-$t" "v$t"; done
assert_eq "volume line" "sessions: 1 file rolled up into weeks/$CUR_WEEK.md" "$(REVIEWS_DIR="$R" SESSION_LIMIT=2 bash "$SCRIPTS/rollup.sh" | sed -n 1p)"
assert_eq "oldest went"  "1" "$(grep -c "^# $TODAY-0900.md — rolled up" "$R/weeks/$CUR_WEEK.md")"
assert_eq "newer stayed" "2" "$(ls "$R/sessions" | wc -l | tr -d ' ')"

# unparseable name is warned about and kept
R="$(fresh_reviews)"; printf 'x\n' > "$R/sessions/notes.md"
err="$(REVIEWS_DIR="$R" SESSION_LIMIT=0 bash "$SCRIPTS/rollup.sh" 2>&1 >/dev/null)"
assert_eq "warned"  "1" "$(printf '%s\n' "$err" | grep -c 'could not parse timestamp')"
assert_eq "kept"    "1" "$(ls "$R/sessions/notes.md" | wc -l | tr -d ' ')"

# compact-bucket.sh
TOOLBIN="$TMPROOT/bin"; mkdir -p "$TOOLBIN" "$TMPROOT/zstdbin"
for t in bash sh cat wc tr head grep dirname basename mkdir mktemp sed cksum ls env; do
  ln -sf "$(command -v "$t")" "$TOOLBIN/$t"
done
cat > "$TMPROOT/zstdbin/zstd" <<'SHIM'
#!/bin/sh
[ "$1" = -q ] && [ "$2" = -o ] || exit 2
[ -e "$3" ] && exit 1
cat "$4" > "$3"
SHIM
chmod +x "$TMPROOT/zstdbin/zstd"

bucket() {
  local dir="$1/$2" name="$3" n="$4" i
  mkdir -p "$dir"
  printf '# Rolled-up reviews — %s\n' "$name" > "$dir/$name.md"
  for ((i = 1; i <= n; i++)); do printf 'line %s\n' "$i" >> "$dir/$name.md"; done
}
run_compact() {
  PATH="$TOOLBIN:$TMPROOT/zstdbin" COMPACT_LINES_THRESHOLD=5 bash "$SCRIPTS/compact-bucket.sh" "$@"
}

S="$TMPROOT/slug"; bucket "$S" months 2026-01 3
assert_eq "under threshold" "0" "$(run_compact "$S/months/2026-01.md" months; echo $?)"

bucket "$S" months 2026-02 10
out="$(run_compact "$S/months/2026-02.md" months)"; rc=$?
assert_eq "oversize exit"     "10" "$rc"
assert_eq "archive path"      "$S/_archive/months/2026-02.md.zst" "$(printf '%s\n' "$out" | sed -n 1p)"
assert_eq "archive exists"    "1" "$(ls "$S/_archive/months/2026-02.md.zst" | wc -l | tr -d ' ')"
assert_eq "temp exists"       "1" "$(ls "$(printf '%s\n' "$out" | sed -n 2p)" | wc -l | tr -d ' ')"

bucket "$S" months 2026-02 10
assert_eq "collision suffix"  "$S/_archive/months/2026-02.md.zst.2" "$(run_compact "$S/months/2026-02.md" months | sed -n 1p)"

bucket "$S" years 2027 10
before="$(ls "$TMPDIR" | wc -l | tr -d ' ')"
out="$(run_compact --dry-run "$S/years/2027.md" years)"; rc=$?
assert_eq "dry-run exit"      "10" "$rc"
assert_eq "dry-run silent"    ""   "$out"
assert_eq "dry-run no archive" "0" "$(ls "$S/_archive/years" 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "dry-run no temp" "$before" "$(ls "$TMPDIR" | wc -l | tr -d ' ')"

printf '# Rolled-up reviews — 2026-03 (compacted 2026-04-01 from 3 source reviews)\n' > "$S/months/2026-03.md"
for i in 1 2 3 4 5 6 7 8; do printf -- '- bullet %s\n' "$i" >> "$S/months/2026-03.md"; done
assert_eq "oversize sentinel, no new blocks" "0" "$(run_compact --dry-run "$S/months/2026-03.md" months; echo $?)"
printf '\n---\n\n# 2026-03-09-1200.md — rolled up 2026-04-02\n\nx\n' >> "$S/months/2026-03.md"
assert_eq "sentinel with new block" "10" "$(run_compact --dry-run "$S/months/2026-03.md" months; echo $?)"

err="$(PATH="$TOOLBIN" COMPACT_LINES_THRESHOLD=5 bash "$SCRIPTS/compact-bucket.sh" "$S/years/2027.md" years 2>&1 >/dev/null; echo "rc=$?")"
assert_eq "zstd missing rc"   "1" "${err##*rc=}"
assert_eq "zstd install hint" "1" "$(printf '%s\n' "$err" | grep -c 'brew install zstd')"

sum="$(cksum < "$S/years/2027.md")"
assert_eq "bad tier"            "1" "$(run_compact "$S/years/2027.md" days 2>/dev/null; echo $?)"
assert_eq "bad tier untouched"  "$sum" "$(cksum < "$S/years/2027.md")"
assert_eq "bad tier no archive" "0" "$(ls -d "$S/_archive/days" 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "missing file"        "1" "$(run_compact "$S/years/none.md" years 2>/dev/null; echo $?)"
assert_eq "missing no archive"  "0" "$(ls "$S/_archive/years" 2>/dev/null | wc -l | tr -d ' ')"

printf '\nTotal: %d pass, %d fail\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
