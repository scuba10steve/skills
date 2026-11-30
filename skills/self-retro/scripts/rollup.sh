#!/usr/bin/env bash
#
# rollup.sh — tiered rollup helper for the self-retro skill.
#
# Rolls older review files up into larger-tier bucket files so git's zlib+delta
# compression stays effective. Plain-text append only — never gzip/base64/binary
# (that would defeat git's delta compression and make the repo grow faster).
#
# Tiers:
#   sessions/YYYY-MM-DD-HHMM.md  -> weeks/YYYY-Www.md
#   weeks/YYYY-Www.md            -> months/YYYY-MM.md
#   months/YYYY-MM.md            -> years/YYYY.md
#   years/                        (terminal; never rolled up)
#
# Rollup trigger: a file is rolled up into the next tier if EITHER
#   (a) its bucket key is strictly older than today's bucket key for that tier
#       (i.e., it belongs to a closed period — past week / past month / past year),
#   OR
#   (b) the source tier holds more files than its LIMIT (oldest-first excess).
# The two rules union, so quiet projects still get timely calendar-based rollups
# and busy projects still get volume-based pressure relief.
#
# Env vars (all optional):
#   REVIEWS_DIR    base dir (default: .claude/reviews)
#   SESSION_LIMIT  volume threshold for sessions/ (default: 20)
#   WEEK_LIMIT     volume threshold for weeks/    (default: 12)
#   MONTH_LIMIT    volume threshold for months/   (default: 12)

set -euo pipefail

REVIEWS_DIR="${REVIEWS_DIR:-.claude/reviews}"
SESSION_LIMIT="${SESSION_LIMIT:-20}"
WEEK_LIMIT="${WEEK_LIMIT:-12}"
MONTH_LIMIT="${MONTH_LIMIT:-12}"

mkdir -p "$REVIEWS_DIR/sessions" "$REVIEWS_DIR/weeks" "$REVIEWS_DIR/months" "$REVIEWS_DIR/years"

today="$(date "+%Y-%m-%d")"

# Detect date flavor once: BSD date (macOS, uses -j/-f to parse) vs GNU date
# (Linux, uses -d). Probed with a known-good parse rather than sniffing
# `date --version`, since that flag itself differs across platforms.
if date -jf "%Y-%m-%d" "1970-01-01" "+%Y" >/dev/null 2>&1; then
  DATE_FLAVOR=bsd
else
  DATE_FLAVOR=gnu
fi

# Derive bucket key for a session file.
# Input: basename like "YYYY-MM-DD-HHMM.md"
# Output: "YYYY-Www" (ISO-week-year + ISO week number).
# We use %G (ISO-week-year), not %Y, because at year boundaries the ISO week
# can belong to the previous or next calendar year (e.g. 2025-12-29 -> 2026-W01).
session_to_week_bucket() {
  local base="$1"
  local stem="${base%.md}"
  # stem is YYYY-MM-DD-HHMM
  if [[ "$DATE_FLAVOR" == bsd ]]; then
    date -jf "%Y-%m-%d-%H%M" "$stem" "+%G-W%V" 2>/dev/null
  else
    local y="${stem:0:4}" m="${stem:5:2}" d="${stem:8:2}" hh="${stem:11:2}" mi="${stem:13:2}"
    date -d "${y}-${m}-${d} ${hh}:${mi}" "+%G-W%V" 2>/dev/null
  fi
}

# Derive bucket key for a week file.
# Input: basename like "YYYY-Www.md"  (uppercase W)
# Output: "YYYY-MM" for the month containing the Monday of that ISO week.
#
# Neither BSD nor GNU date's strptime can parse %G/%V/%u as inputs, so we
# compute Monday of ISO week N manually: Jan 4 is always in ISO week 1, so
#   Monday(year, week) = Jan4(year) - (dow(Jan4) - 1) + (week - 1) * 7 days.
week_to_month_bucket() {
  local base="$1"
  local stem="${base%.md}"      # YYYY-Www
  local year="${stem%-W*}"       # YYYY
  local week="${stem#*-W}"       # ww (may have leading zero, fine for arithmetic)
  # Strip leading zero to avoid octal interpretation (08, 09).
  week=$((10#$week))

  local jan4_epoch jan4_dow offset_days target_epoch
  if [[ "$DATE_FLAVOR" == bsd ]]; then
    jan4_epoch="$(date -jf "%Y-%m-%d" "$year-01-04" "+%s" 2>/dev/null)" || return 1
    jan4_dow="$(date -jf "%Y-%m-%d" "$year-01-04" "+%u" 2>/dev/null)" || return 1
  else
    jan4_epoch="$(date -d "$year-01-04" "+%s" 2>/dev/null)" || return 1
    jan4_dow="$(date -d "$year-01-04" "+%u" 2>/dev/null)" || return 1
  fi
  offset_days=$(( (week - 1) * 7 - (jan4_dow - 1) ))
  target_epoch=$(( jan4_epoch + offset_days * 86400 ))
  if [[ "$DATE_FLAVOR" == bsd ]]; then
    date -jf "%s" "$target_epoch" "+%Y-%m" 2>/dev/null
  else
    date -d "@$target_epoch" "+%Y-%m" 2>/dev/null
  fi
}

# Derive bucket key for a month file.
# Input: basename like "YYYY-MM.md"
# Output: "YYYY"
month_to_year_bucket() {
  local base="$1"
  echo "${base:0:4}"
}

# Append $src's content to $dst (creating $dst with a header if needed).
# Produces:
#   (on first write)
#   # Rolled-up reviews — <bucket>
#
#   ---
#
#   # <src basename> — rolled up <YYYY-MM-DD>
#
#   <src content>
append_to_bucket() {
  local src="$1" dst="$2" bucket="$3"
  local base
  base="$(basename "$src")"

  if [[ ! -e "$dst" ]]; then
    printf '# Rolled-up reviews — %s\n' "$bucket" > "$dst"
  fi

  {
    printf '\n---\n\n'
    printf '# %s — rolled up %s\n\n' "$base" "$today"
    cat "$src"
    # Guarantee a trailing newline so the next entry's blank line is clean
    # even if the source file didn't end with one.
    printf '\n'
  } >> "$dst"
}

# Generic tier rollup.
#   rollup_tier <src_tier> <dst_tier> <limit> <bucket_fn> <current_bucket>
# bucket_fn receives the source basename on argv and prints the bucket key
# (without .md) to stdout. It must return non-zero if parsing fails.
# current_bucket is today's bucket key for this tier — any file whose bucket
# key is lex-less-than current_bucket belongs to a closed period and rolls up.
rollup_tier() {
  local src_tier="$1" dst_tier="$2" limit="$3" bucket_fn="$4" current_bucket="$5"
  local src_dir="$REVIEWS_DIR/$src_tier"
  local dst_dir="$REVIEWS_DIR/$dst_tier"

  # Collect *.md files, sorted oldest-first (lex sort is chronological because
  # every filename in every tier starts with an ISO-ordered date prefix).
  local files=()
  while IFS= read -r -d '' f; do
    files+=("$f")
  done < <(find "$src_dir" -maxdepth 1 -type f -name '*.md' -print0 2>/dev/null | LC_ALL=C sort -z)

  local count=${#files[@]}
  if (( count == 0 )); then
    printf '%s: no rollup needed\n' "$src_tier"
    return 0
  fi

  # Resolve bucket key for each file (empty string = unparseable → skip later).
  local -a file_buckets=()
  local -a roll=()
  local i base bucket
  for (( i=0; i<count; i++ )); do
    base="$(basename "${files[$i]}")"
    if ! bucket="$("$bucket_fn" "$base")" || [[ -z "$bucket" ]]; then
      file_buckets+=("")
    else
      file_buckets+=("$bucket")
    fi
    roll+=(0)
  done

  # Rule (a): past-period — bucket strictly older than current_bucket.
  # Lex comparison works: all bucket keys are zero-padded ISO strings.
  for (( i=0; i<count; i++ )); do
    bucket="${file_buckets[$i]}"
    if [[ -n "$bucket" && "$bucket" < "$current_bucket" ]]; then
      roll[$i]=1
    fi
  done

  # Rule (b): volume — if total count exceeds limit, mark the oldest excess.
  if (( count > limit )); then
    local over=$(( count - limit ))
    for (( i=0; i<over; i++ )); do
      roll[$i]=1
    done
  fi

  local rolled=0 last_bucket="" dst
  for (( i=0; i<count; i++ )); do
    if (( roll[$i] == 0 )); then continue; fi
    bucket="${file_buckets[$i]}"
    base="$(basename "${files[$i]}")"
    if [[ -z "$bucket" ]]; then
      printf 'warning: %s/%s: could not parse timestamp, skipping\n' "$src_tier" "$base" >&2
      continue
    fi
    dst="$dst_dir/$bucket.md"
    append_to_bucket "${files[$i]}" "$dst" "$bucket"
    rm -- "${files[$i]}"
    rolled=$(( rolled + 1 ))
    last_bucket="$bucket"
  done

  if (( rolled == 0 )); then
    printf '%s: no rollup needed\n' "$src_tier"
  elif (( rolled == 1 )); then
    printf '%s: 1 file rolled up into %s/%s.md\n' "$src_tier" "$dst_tier" "$last_bucket"
  else
    printf '%s: %d files rolled up into %s/\n' "$src_tier" "$rolled" "$dst_tier"
  fi
}

# Today's bucket keys per tier. Used to detect past-period files that must roll
# up regardless of count. week_to_month_bucket consumes a basename-like input,
# so we append ".md" to match its input contract.
current_week_bucket="$(date "+%G-W%V")"
current_month_bucket="$(week_to_month_bucket "${current_week_bucket}.md")"
current_year_bucket="$(date "+%Y")"

rollup_tier sessions weeks  "$SESSION_LIMIT" session_to_week_bucket "$current_week_bucket"
rollup_tier weeks    months "$WEEK_LIMIT"    week_to_month_bucket   "$current_month_bucket"
rollup_tier months   years  "$MONTH_LIMIT"   month_to_year_bucket   "$current_year_bucket"

exit 0
