#!/usr/bin/env bash
# pr-context — assignee, reviewers and PR/MR template context for the pr skill.
# In library mode (sourced by the test harness) skip set -euo pipefail and do not dispatch.
if [[ -z "${PR_CONTEXT_LIB:-}" ]]; then set -euo pipefail; fi

pc_usage() {
    cat <<'USAGE'
Usage: pr-context [--repo <path>] [--base <branch>] [--target <project-path>]
                  [--verify <file>] [--expect-assignee <login>]
                  [--expect-reviewers <logins>] [--help]

Emits one JSON document: repository, current user, changed files and the
context needed to pick an assignee, reviewers and a PR/MR template.

  --repo <path>              Repository to inspect (default: current directory)
  --base <branch>            Base branch (default: origin/HEAD, then main, then master)
  --target <project-path>    Diff against this parent project's base branch (fork workflow)
  --verify <file>            Verify an applied PR/MR against this resolved document
  --expect-assignee <login>  With --verify: the assignee that should be set
  --expect-reviewers <list>  With --verify: the reviewers that should be set
  -h, --help                 This help
USAGE
}

pc_main() {
    local repo="." base="" target="" verify="" expect_assignee="" expect_reviewers="" rc=0
    while (( $# )); do
        case "$1" in
            --repo|--base|--target|--verify|--expect-assignee|--expect-reviewers)
                [[ $# -ge 2 ]] || { echo "$1 needs a value" >&2; return 1; }
                case "$1" in
                    --repo) repo="$2" ;;
                    --base) base="$2" ;;
                    --target) target="$2" ;;
                    --verify) verify="$2" ;;
                    --expect-assignee) expect_assignee="$2" ;;
                    --expect-reviewers) expect_reviewers="$2" ;;
                esac
                shift 2 ;;
            -h|--help) pc_usage; return 0 ;;
            *) echo "Unknown flag: $1" >&2; pc_usage >&2; return 1 ;;
        esac
    done
    command -v jq >/dev/null 2>&1 || { echo "jq is required" >&2; return 1; }
    PC_ERRORS=$(mktemp "${TMPDIR:-/tmp}/pc-errors.XXXXXX")
    export PC_ERRORS
    pc_resolve "$repo" "$base" "$target" || rc=$?
    rm -f "$PC_ERRORS"
    return "$rc"
}

# pc_note <step> <text> -> appends an error row to $PC_ERRORS
pc_note() {
    jq -nc --arg step "$1" --arg text "$(printf '%s' "$2" | pc_redact)" \
        '{step: $step, text: $text}' >> "$PC_ERRORS"
}

pc_resolve() {
    local repo="$1" base_arg="$2" target="$3" root url parsed host path forge
    local base="" base_ref="" diff_ref="" bb me="" files="" rc=0 clone_url fetch_err diff_ok=0
    root=$(pc_repo_root "$repo") || { echo "Not a git repository: $repo" >&2; return 2; }
    url=$(git -C "$root" remote get-url origin 2>/dev/null) || url=""
    [[ -n "$url" ]] || { echo "No origin remote in $root" >&2; return 2; }
    parsed=$(pc_parse_remote "$url")
    [[ -n "$parsed" ]] || { echo "Cannot parse origin url: $url" >&2; return 2; }
    host="${parsed%%$'\t'*}"
    path="${parsed#*$'\t'}"
    forge=$(pc_detect_forge "$host")

    if bb=$(pc_base_branch "$root" "$base_arg"); then
        base="${bb%%$'\t'*}"
        base_ref="${bb#*$'\t'}"
        diff_ref="$base_ref"
        if [[ -n "$target" ]]; then
            base_ref=""; diff_ref=""
            if clone_url=$(pc_target_url "$forge" "$host" "$target") && [[ -n "$clone_url" ]]; then
                if fetch_err=$(pc_fetch_target_base "$root" "$clone_url" "$base" 2>&1); then
                    diff_ref="FETCH_HEAD"
                    base_ref="FETCH_HEAD:$target/$base"
                else
                    pc_note target "$fetch_err"
                fi
            else
                pc_note target "cannot resolve clone url for $target"
            fi
        fi
    else
        pc_note base "no base branch found: origin/HEAD, origin/main and origin/master are all absent"
    fi

    if [[ -n "$diff_ref" ]]; then
        files=$(pc_changed_files "$root" "$diff_ref") || rc=$?
        case "$rc" in
            0) diff_ok=1 ;;
            3) diff_ok=1; pc_note changed_files "no commits ahead of $diff_ref" ;;
            *) pc_note changed_files "cannot diff against $diff_ref" ;;
        esac
    fi

    case "$forge" in
        github|gitlab) me=$(pc_me "$forge" "$host" "$path") ;;
    esac

    jq -n --arg forge "$forge" --arg host "$host" --arg path "$path" --arg dir "$root" \
        --arg base "$base" --arg base_ref "$base_ref" --arg target "$target" --arg me "$me" \
        --arg files "$files" --argjson diff_ok "$diff_ok" --slurpfile errors "$PC_ERRORS" '
        {repo: {forge: $forge, host: $host, path: $path, dir: $dir,
                base: (if $base == "" then null else $base end),
                base_ref: (if $base_ref == "" then null else $base_ref end),
                target: (if $target == "" then null else $target end)},
         me: (if $me == "" then null else {login: $me} end),
         changed_files: (if $diff_ok == 1 then [$files | splits("\n") | select(. != "")] else null end),
         codeowners: null, reviewers: null, reviewers_source: null,
         history: null, unresolved: null, template: null,
         errors: $errors}'
}

pc_repo_root() {
    git -C "$1" rev-parse --show-toplevel 2>/dev/null
}

# pc_parse_remote <url> -> host<TAB>path  (empty if unparseable)
pc_parse_remote() {
    local url="${1:-}" host path
    [[ -n "$url" ]] || return 0
    while [[ "$url" == */ ]]; do url="${url%/}"; done
    url="${url%.git}"
    case "$url" in
        https://*|http://*|ssh://*)
            url="${url#*://}"
            host="${url%%/*}"
            path="${url#*/}"
            [[ "$url" == */* ]] || return 0
            ;;
        *@*:*)
            url="${url#*@}"
            host="${url%%:*}"
            path="${url#*:}"
            ;;
        *) return 0 ;;
    esac
    host="${host##*@}"
    host="${host%%:*}"
    path="${path#/}"
    [[ -n "$host" && -n "$path" ]] || return 0
    printf '%s\t%s\n' "$host" "$path"
}

pc_detect_forge() {
    local host="$1"
    if [[ "$host" == "github.com" ]]; then printf 'github'
    elif glab auth status --hostname "$host" >/dev/null 2>&1; then printf 'gitlab'
    elif gh auth status --hostname "$host" >/dev/null 2>&1; then printf 'github'
    elif [[ "$host" == *gitlab* ]]; then printf 'gitlab'
    else printf 'unknown'
    fi
}

# pc_base_branch <root> <base or ""> -> base<TAB>base_ref
pc_base_branch() {
    local root="$1" base="$2" head b
    if [[ -z "$base" ]]; then
        head=$(git -C "$root" symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null) || head=""
        head="${head#refs/remotes/origin/}"
        for b in "$head" main master; do
            [[ -n "$b" ]] || continue
            if git -C "$root" rev-parse --verify -q "refs/remotes/origin/$b" >/dev/null 2>&1; then
                base="$b"; break
            fi
        done
    fi
    [[ -n "$base" ]] || return 1
    printf '%s\torigin/%s\n' "$base" "$base"
}

# pc_target_url <forge> <host> <project-path> -> clone URL of the target project; non-zero on failure
pc_target_url() {
    local forge="$1" host="$2" target="$3" enc raw
    case "$forge" in
        gitlab)
            enc="${target//\//%2F}"
            raw=$(pc_cli target glab api -R "$host/$target" "projects/$enc") || return 1
            jq -r '.http_url_to_repo // empty' <<<"$raw" ;;
        github)
            pc_cli target gh api --hostname "$host" "repos/$target" --jq .clone_url ;;
        *) return 1 ;;
    esac
}

# pc_fetch_target_base <root> <clone-url> <base> -> fetches the base into FETCH_HEAD
pc_fetch_target_base() {
    git -C "$1" fetch --no-tags "$2" "$3"
}

# pc_changed_files <root> <base_ref> -> paths, one per line; exit 3 when HEAD is not ahead
pc_changed_files() {
    local root="$1" ref="$2" mb count
    mb=$(git -C "$root" merge-base "$ref" HEAD 2>/dev/null) || return 1
    count=$(git -C "$root" rev-list --count "$mb..HEAD" 2>/dev/null) || return 1
    [[ "$count" -gt 0 ]] || return 3
    git -C "$root" diff --name-only "$mb" HEAD
}

# pc_redact: stdin -> stdout, tokens replaced by [redacted], then cut to 300 characters
pc_redact() {
    local s
    s=$(sed -E \
        -e 's/glpat-[A-Za-z0-9_-]+/[redacted]/g' \
        -e 's/gh[a-z]_[A-Za-z0-9_]+/[redacted]/g' \
        -e 's/Bearer[[:space:]]+[^[:space:]]+/[redacted]/g')
    printf '%s' "${s:0:300}"
}

# pc_cli <step> <cli> [args...] -> CLI stdout; on failure records an error row and returns its status
pc_cli() {
    local step="$1" cli="$2" errf rc=0
    shift 2
    errf=$(mktemp "${TMPDIR:-/tmp}/pc-cli.XXXXXX")
    env -u GLAB_DEBUG_HTTP -u GH_DEBUG -u DEBUG "$cli" "$@" 2>"$errf" || rc=$?
    if (( rc != 0 )); then
        jq -nc --arg step "$step" --arg command "$cli $*" --arg text "$(pc_redact < "$errf")" \
            '{step: $step, command: $command, text: $text}' >> "$PC_ERRORS"
    fi
    rm -f "$errf"
    return "$rc"
}

# pc_me <forge> <host> <path> -> login; empty on failure
pc_me() {
    local forge="$1" host="$2" path="$3" raw
    case "$forge" in
        github) pc_cli me gh api --hostname "$host" user --jq .login || return 0 ;;
        gitlab) raw=$(pc_cli me glab api -R "$host/$path" user) || return 0
                jq -r '.username // empty' <<<"$raw" ;;
    esac
}

if [[ -z "${PR_CONTEXT_LIB:-}" ]]; then
    trap 'rm -f "${PC_ERRORS:-}"' EXIT
    pc_main "$@"
fi
