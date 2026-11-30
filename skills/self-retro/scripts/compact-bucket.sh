#!/usr/bin/env bash
#
# compact-bucket.sh — deterministic plumbing for the self-retro skill's
# post-rollup compaction step.
#
# Given a bucket file path and tier name, decides whether the file needs LLM-
# driven compaction. If yes, archives the original to a sibling _archive/
# directory as a zstd file (with collision-suffix handling) and prints the
# archive path + a temp output path on stdout, then exits 10 to signal the
# caller that it should dispatch the compactor subagent. Otherwise exits 0.
#
# This script never invokes an LLM. The caller (self-retro SKILL.md) handles
# the subagent dispatch, response capture, and atomic rename.
#
# Usage:
#   compact-bucket.sh [--dry-run] <bucket-file-path> <tier>
#
# Args:
#   --dry-run           decide only: exit 10 without archiving or printing
#                       anything when compaction is needed
#   <bucket-file-path>  absolute or relative path to a months/<bucket>.md or
#                       years/<bucket>.md file inside ~/.claude/reviews/<slug>/
#   <tier>              literal "months" or "years"
#
# Exit codes:
#   0   no action needed (file below threshold OR already compacted and still
#       below threshold)
#   10  compaction needed (with --dry-run: nothing archived, nothing printed);
#       otherwise stdout has two lines:
#         line 1: archive path the original was zstd-written to
#         line 2: mktemp path the caller should write compactor output to
#   1   error (bad args, zstd missing, archive write failed, etc.)
#
# Env vars (all optional):
#   COMPACT_BYTES_THRESHOLD   bytes threshold (default: 163840 = 160 KB)
#   COMPACT_LINES_THRESHOLD   line-count threshold (default: 2000)

set -euo pipefail

COMPACT_BYTES_THRESHOLD="${COMPACT_BYTES_THRESHOLD:-163840}"
COMPACT_LINES_THRESHOLD="${COMPACT_LINES_THRESHOLD:-2000}"

usage() {
  cat <<'USAGE_EOF' >&2
Usage: compact-bucket.sh [--dry-run] <bucket-file-path> <tier>

  <bucket-file-path>  path to months/<bucket>.md or years/<bucket>.md
  <tier>              literal "months" or "years"

Exit 0: no action. Exit 10: compaction needed (archive + temp path on stdout,
nothing with --dry-run).
USAGE_EOF
  exit 1
}

dry_run=0
if [[ $# -eq 3 && "$1" == "--dry-run" ]]; then
  dry_run=1
  shift
fi

if [[ $# -ne 2 ]]; then
  usage
fi

bucket_file="$1"
tier="$2"

if [[ ! -f "$bucket_file" ]]; then
  echo "compact-bucket.sh: not a file: $bucket_file" >&2
  exit 1
fi

case "$tier" in
  months|years) ;;
  *)
    echo "compact-bucket.sh: tier must be 'months' or 'years' (got: $tier)" >&2
    exit 1
    ;;
esac

is_oversize() {
  # Returns 0 if the file exceeds EITHER threshold.
  local file="$1"
  local bytes lines
  bytes="$(wc -c < "$file" | tr -d '[:space:]')"
  lines="$(wc -l < "$file" | tr -d '[:space:]')"
  if (( bytes > COMPACT_BYTES_THRESHOLD )) || (( lines > COMPACT_LINES_THRESHOLD )); then
    return 0
  fi
  return 1
}

# Decision matrix:
#   not oversize                                  → exit 0 (no action)
#   oversize + already compacted + no new blocks  → exit 0 (already as small as it gets)
#   oversize + already compacted + new blocks     → re-compaction needed → continue
#   oversize + not yet compacted                  → first compaction needed → continue
if ! is_oversize "$bucket_file"; then
  exit 0
fi

# Short-circuit: if the file is already compacted (sentinel on line 1) AND no
# new raw review blocks have been appended below it, there's nothing to
# re-compact. Exit 0 rather than dispatching a wasted subagent call. This
# matters when first-compaction output stayed above threshold (e.g., a very
# content-dense month with many distinct patterns) — without this check, every
# subsequent /self-review burns a subagent call only to have the sanity check
# reject same-size output.
#
# Anchored regex prevents false positives from prose containing "(compacted "
# elsewhere. Uses grep -qE (not bash =~) because the em-dash is a 3-byte
# UTF-8 char that silently breaks =~ on macOS.
COMPACTION_SENTINEL_REGEX='^# Rolled-up reviews — .+ \(compacted [0-9]{4}-[0-9]{2}-[0-9]{2} from [0-9]+ source reviews?\)$'
if head -n 1 "$bucket_file" | grep -qE "$COMPACTION_SENTINEL_REGEX"; then
  new_blocks="$(grep -cE '^# .+\.md — rolled up [0-9]{4}-[0-9]{2}-[0-9]{2}$' "$bucket_file" || true)"
  if (( new_blocks == 0 )); then
    exit 0
  fi
fi

if [[ $dry_run == 1 ]]; then
  exit 10
fi

# We're past the size and short-circuit checks — file is oversize and either
# not yet compacted, or compacted with new blocks to merge. Verify zstd is
# available before doing any further work.
if ! command -v zstd >/dev/null 2>&1; then
  cat >&2 <<'ZSTD_EOF'
compact-bucket.sh: zstd not found in PATH. Install with:
  brew install zstd          (macOS)
  apt-get install zstd       (Debian/Ubuntu)
Cannot compact this bucket without zstd.
ZSTD_EOF
  exit 1
fi

# Derive the project slug directory from the bucket file path.
#   .../<slug>/months/2026-04.md  →  slug_dir = .../<slug>
#   .../<slug>/years/2026.md      →  slug_dir = .../<slug>
bucket_dir="$(cd "$(dirname "$bucket_file")" && pwd)"  # .../<slug>/<tier>
slug_dir="$(dirname "$bucket_dir")"                     # .../<slug>
bucket_basename="$(basename "$bucket_file")"            # e.g. 2026-04.md

archive_dir="$slug_dir/_archive/$tier"
mkdir -p "$archive_dir"

# Compute archive path with collision suffix. First write: <bucket>.md.zst.
# Subsequent re-compactions: <bucket>.md.zst.2, .zst.3, ...
#
# Single-writer assumption: the loop probes for free suffix names without
# locking. Two concurrent runs against the same bucket could in theory pick
# the same suffix; zstd's default (no -f flag) refuses to overwrite, so the
# second writer fails loudly rather than corrupting silently. Acceptable
# for a personal /self-review workflow; revisit if multi-machine concurrent
# use becomes a thing.
archive_path="$archive_dir/$bucket_basename.zst"
if [[ -e "$archive_path" ]]; then
  i=2
  while [[ -e "$archive_dir/$bucket_basename.zst.$i" ]]; do
    i=$((i + 1))
  done
  archive_path="$archive_dir/$bucket_basename.zst.$i"
fi

# Write the archive (zstd -q: quiet; -o: output path).
if ! zstd -q -o "$archive_path" "$bucket_file"; then
  echo "compact-bucket.sh: zstd archive failed at $archive_path" >&2
  exit 1
fi

# Allocate a temp path for the caller to write compactor output into.
temp_path="$(mktemp "${TMPDIR:-/tmp}/compact-bucket.XXXXXX")"

# Stdout contract (two lines): archive path, then temp path.
printf '%s\n%s\n' "$archive_path" "$temp_path"

exit 10
