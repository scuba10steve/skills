#!/usr/bin/env bash
# update-status — report installs of the skills pack and what an update would do.
# In library mode (sourced by the test harness) skip set -euo pipefail and do not dispatch.
if [[ -z "${UPDATE_STATUS_LIB:-}" ]]; then set -euo pipefail; fi

US_REPO="scuba10steve/skills"
US_DEFAULT_REMOTE="https://github.com/scuba10steve/skills.git"
US_HARNESSES="claude codex gemini duo kiro cursor opencode"

US_SCRATCH=""
US_GIT=""
US_TAG=""
US_TAG_SHA=""
US_BRANCH=""
US_HEAD_SHA=""
US_HARNESS=""
US_ROWS=""
US_ERRS=""

us_usage() {
    cat <<'USAGE'
Usage: update-status [--harness <name>] [--help]

Emits one JSON document: the installs of the skills pack found under
$HOME, the latest release and default-branch head of the pack's remote,
and what an update would change. Read-only.

  --harness <name>   Harness the agent runs in: claude, codex, gemini,
                     duo, kiro, cursor or opencode
  -h, --help         This help
USAGE
}

us_cleanup() {
    [[ -n "$US_SCRATCH" ]] && rm -rf "$US_SCRATCH"
    return 0
}

us_err() {
    local row
    row=$(jq -nc --arg text "$1" '{text: $text}') || row='{"text":"internal: error row failed"}'
    US_ERRS="${US_ERRS}${row}"$'\n'
}

us_remote_init() {
    local remote="${UPDATE_REMOTE:-$US_DEFAULT_REMOTE}" dir clone_err tags t
    US_GIT=""; US_TAG=""; US_TAG_SHA=""; US_BRANCH=""; US_HEAD_SHA=""
    dir="$US_SCRATCH/remote.git"
    clone_err="$US_SCRATCH/clone.err"
    if ! GIT_TERMINAL_PROMPT=0 git clone -q --bare --filter=blob:none "$remote" "$dir" >/dev/null 2>"$clone_err"; then
        us_err "remote unreachable: $(grep -v '^[[:space:]]*$' "$clone_err" | head -n 1)"
        return 0
    fi
    US_BRANCH=$(git -C "$dir" symbolic-ref --short HEAD 2>/dev/null) || US_BRANCH=""
    US_HEAD_SHA=$(git -C "$dir" rev-parse --verify -q "HEAD^{commit}" 2>/dev/null) || US_HEAD_SHA=""
    if [[ -z "$US_BRANCH" || -z "$US_HEAD_SHA" ]]; then
        US_BRANCH=""; US_HEAD_SHA=""
        us_err "remote default branch could not be determined"
        return 0
    fi
    US_GIT="$dir"
    tags=$(git -C "$dir" tag -l 2>/dev/null | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -t. -k1.2,1n -k2,2n -k3,3n | tail -n 1) || tags=""
    t="$tags"
    if [[ -n "$t" ]]; then
        US_TAG="$t"
        US_TAG_SHA=$(git -C "$dir" rev-parse --verify -q "$t^{commit}" 2>/dev/null) || US_TAG_SHA=""
    fi
    return 0
}

us_remote_json() {
    local status=ok
    [[ -n "$US_GIT" ]] || status=unreachable
    jq -nc --arg status "$status" --arg tag "$US_TAG" --arg tag_sha "$US_TAG_SHA" \
        --arg branch "$US_BRANCH" --arg sha "$US_HEAD_SHA" '
        def nn: if . == "" then null else . end;
        {status: $status, latest_tag: ($tag | nn), latest_tag_sha: ($tag_sha | nn),
         default_branch: ($branch | nn), default_sha: ($sha | nn)}'
}

us_emit() {
    local remote out
    remote=$(us_remote_json) || remote='null'
    if out=$(jq -n --arg repo "$US_REPO" --argjson remote "$remote" \
        --slurpfile installs <(printf '%s' "$US_ROWS") \
        --slurpfile errors <(printf '%s' "$US_ERRS") '
        {repo: $repo, remote: $remote, installs: $installs,
         not_inspected: [
           {what: "cursor", why: "no install record or update command known"},
           {what: "kiro", why: "no install record or update command known"},
           {what: "project-level skills lock files", why: "only the user-level lock under $HOME is read"}],
         errors: $errors}' 2>/dev/null) && [[ -n "$out" ]]; then
        printf '%s\n' "$out"
    else
        jq -nc --arg repo "$US_REPO" '{repo: $repo, remote: null, installs: [], not_inspected: [], errors: [{text: "internal: document assembly failed"}]}'
    fi
}

us_main() {
    local h ok
    while (( $# )); do
        case "$1" in
            --harness)
                [[ $# -ge 2 ]] || { echo "--harness needs a value" >&2; return 1; }
                ok=0
                for h in $US_HARNESSES; do [[ "$2" == "$h" ]] && ok=1; done
                (( ok )) || { echo "Unknown harness: $2" >&2; return 1; }
                US_HARNESS="$2"; shift 2 ;;
            -h|--help) us_usage; return 0 ;;
            *) echo "Unknown flag: $1" >&2; us_usage >&2; return 1 ;;
        esac
    done
    command -v jq >/dev/null 2>&1 || { echo "jq is required" >&2; return 2; }
    command -v git >/dev/null 2>&1 || { echo "git is required" >&2; return 2; }
    US_SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/update-status.XXXXXX") || { echo "cannot create scratch directory" >&2; return 2; }
    trap us_cleanup EXIT
    us_remote_init
    us_emit
}

if [[ -z "${UPDATE_STATUS_LIB:-}" ]]; then
    us_main "$@"
fi
