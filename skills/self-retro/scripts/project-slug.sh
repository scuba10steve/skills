#!/usr/bin/env bash
#
# project-slug.sh — derive a stable project slug for global self-retro storage.
#
# Resolution order:
#   1. `git remote get-url origin` — sanitize to "<owner>-<repo>" form.
#      Stable across git worktrees / conductor workspaces for the same project.
#   2. Fallback: basename of `git rev-parse --show-toplevel`.
#   3. Final fallback: "unknown".
#
# Output: single line on stdout, no trailing newline past what `echo` emits.
# Always exits 0 so callers can use `$(...)` without `set -e` surprises.

set -euo pipefail

sanitize_url() {
  # Accepts forms like:
  #   git@github.com:owner/repo.git
  #   https://github.com/owner/repo.git
  #   https://user@gitlab.example.com/group/sub/repo
  #   ssh://git@host:22/owner/repo.git
  # Emits "owner-repo" (or "group-sub-repo"). Never empty if input non-empty.
  local url="$1"
  # URL-style (scheme://[user@]host[:port]/path): the path starts at the first '/'.
  # scp-style ([user@]host:path): the path starts after the first ':'.
  if [[ "$url" == *://* ]]; then
    url="${url#*://}"        # drop scheme
    url="${url#*@}"          # drop user@
    url="${url#*/}"          # drop host or host:port
  else
    url="${url#*@}"          # drop user@
    url="${url#*:}"          # drop host:
  fi
  url="${url%.git}"          # strip trailing .git
  url="${url//\//-}"         # path separators → dashes
  # Collapse leading/trailing dashes just in case.
  url="${url##-}"
  url="${url%%-}"
  printf '%s' "$url"
}

slug=""

if origin="$(git remote get-url origin 2>/dev/null)" && [[ -n "$origin" ]]; then
  slug="$(sanitize_url "$origin")"
fi

if [[ -z "$slug" ]]; then
  if top="$(git rev-parse --show-toplevel 2>/dev/null)" && [[ -n "$top" ]]; then
    slug="$(basename "$top")"
  fi
fi

if [[ -z "$slug" ]]; then
  slug="unknown"
fi

printf '%s\n' "$slug"
