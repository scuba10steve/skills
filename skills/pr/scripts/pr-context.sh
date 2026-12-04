#!/usr/bin/env bash
# pr-context — assignee, reviewers and PR/MR template context for the pr skill.
# In library mode (sourced by the test harness) skip set -euo pipefail and do not dispatch.
if [[ -z "${PR_CONTEXT_LIB:-}" ]]; then set -euo pipefail; fi

pc_usage() {
    cat <<'USAGE'
Usage: pr-context [--repo <path>] [--base <branch>] [--target <project-path>]
                  [--verify <number>] [--expect-assignee <login>]
                  [--expect-reviewers <logins>] [--help]

Emits one JSON document: repository, current user, changed files and the
context needed to pick an assignee, reviewers and a PR/MR template.

  --repo <path>              Repository to inspect (default: current directory)
  --base <branch>            Base branch (default: origin/HEAD, then main, then master)
  --target <project-path>    Diff against this parent project's base branch (fork workflow)
  --verify <number>          Read back this PR/MR and check its assignee and reviewers
  --expect-assignee <login>  With --verify: the assignee that should be set
  --expect-reviewers <list>  With --verify: the reviewers that should be set
  -h, --help                 This help
USAGE
}

pc_main() {
    local repo="." base="" target="" verify="" expect_assignee="" expect_reviewers="" rc=0 have_ea=0 have_er=0
    while (( $# )); do
        case "$1" in
            --repo|--base|--target|--verify|--expect-assignee|--expect-reviewers)
                [[ $# -ge 2 ]] || { echo "$1 needs a value" >&2; return 1; }
                case "$1" in
                    --repo) repo="$2" ;;
                    --base) base="$2" ;;
                    --target) target="$2" ;;
                    --verify) verify="$2" ;;
                    --expect-assignee) expect_assignee="$2"; have_ea=1 ;;
                    --expect-reviewers) expect_reviewers="$2"; have_er=1 ;;
                esac
                shift 2 ;;
            -h|--help) pc_usage; return 0 ;;
            *) echo "Unknown flag: $1" >&2; pc_usage >&2; return 1 ;;
        esac
    done
    command -v jq >/dev/null 2>&1 || { echo "jq is required" >&2; return 1; }
    PC_ERRORS=$(mktemp "${TMPDIR:-/tmp}/pc-errors.XXXXXX")
    export PC_ERRORS
    pc_scratch_init || { rm -f "$PC_ERRORS"; return 1; }
    if [[ -n "$verify" ]]; then
        pc_verify_run "$repo" "$target" "$verify" "$have_ea" "$expect_assignee" "$have_er" "$expect_reviewers" || rc=$?
    else
        pc_resolve "$repo" "$base" "$target" || rc=$?
    fi
    rm -f "$PC_ERRORS"
    rm -rf "${PC_SCRATCH:-}"
    return "$rc"
}

# pc_note <step> <text> -> appends an error row to $PC_ERRORS
pc_note() {
    jq -nc --arg step "$1" --arg text "$(printf '%s' "$2" | pc_redact)" \
        '{step: $step, text: $text}' >> "$PC_ERRORS"
}

# pc_verify_run <repo> <target> <number> <have_assignee> <assignee> <have_reviewers> <reviewers>
pc_verify_run() {
    local repo="$1" target="$2" number="$3" have_ea="$4" ea="$5" have_er="$6" er="$7"
    local root url parsed host path forge expect=null
    [[ "$number" =~ ^[0-9]+$ ]] || { echo "--verify needs a PR/MR number: $number" >&2; return 1; }
    root=$(pc_repo_root "$repo") || { echo "Not a git repository: $repo" >&2; return 2; }
    url=$(git -C "$root" remote get-url origin 2>/dev/null) || url=""
    [[ -n "$url" ]] || { echo "No origin remote in $root" >&2; return 2; }
    parsed=$(pc_parse_remote "$url")
    [[ -n "$parsed" ]] || { echo "Cannot parse origin url: $url" >&2; return 2; }
    host="${parsed%%$'\t'*}"
    path="${parsed#*$'\t'}"
    forge=$(pc_detect_forge "$host")
    if (( have_ea || have_er )); then
        expect=$(jq -nc --arg ea "$ea" --arg er "$er" '
            {assignee: (if $ea == "" then null else $ea end),
             reviewers: ($er | split(",") | map(gsub("^\\s+|\\s+$"; "") | select(. != "")))}')
    fi
    pc_verify "$forge" "$host" "${target:-$path}" "$number" "$expect"
}

# pc_verify <forge> <host> <project> <number> <expect-json> -> verify document; exit 0 ok, 3 missing, 2 unreadable
pc_verify() {
    local forge="$1" host="$2" project="$3" number="$4" expect="$5" raw="" rc=0 doc
    local norm='{"draft":null,"assignees":[],"reviewers":[]}'
    case "$forge" in
        github) raw=$(pc_cli verify gh pr view "$number" -R "$host/$project" --json assignees,reviewRequests,reviews,isDraft) || rc=$? ;;
        gitlab) raw=$(pc_cli verify glab mr view "$number" -R "$host/$project" -F json) || rc=$? ;;
        *) rc=1; pc_note verify "cannot read $number: unknown forge for $host" ;;
    esac
    if (( rc == 0 )); then
        norm=$(jq -c --arg forge "$forge" --arg org "${project%%/*}" '
            def uniq: reduce .[] as $r ([]; if any(.[]; .login == $r.login and .state == $r.state) then . else . + [$r] end);
            if $forge == "github" then
                {draft: .isDraft,
                 assignees: [.assignees[]? | .login | select(. != null)],
                 reviewers: ([.reviewRequests[]?
                              | if .__typename == "Team" then {login: ((.slug // empty) | $org + "/" + .), kind: "team", state: "requested"}
                                else {login: .login, kind: "user", state: "requested"} end
                              | select(.login != null)]
                             + [.reviews[]? | (.author.login // empty) | {login: ., kind: "user", state: "reviewed"}] | uniq)}
            else
                {draft: .draft,
                 assignees: [.assignees[]? | .username | select(. != null)],
                 reviewers: [.reviewers[]? | select(.username != null) | {login: .username, kind: "user", state: "requested"}]}
            end' <<<"$raw" 2>/dev/null) || {
            rc=1
            norm='{"draft":null,"assignees":[],"reviewers":[]}'
            pc_note verify "cannot parse the response for $number"
        }
    fi
    doc=$(jq -n --argjson number "$number" --argjson n "$norm" --argjson e "$expect" \
        --argjson unreadable "$(( rc != 0 ))" --slurpfile errors "$PC_ERRORS" '
        def lc: ascii_downcase;
        def has($l; $x): any($l[]; lc == ($x | lc));
        def uniqs: reduce .[] as $x ([]; if has(.; $x) then . else . + [$x] end);
        ($n.reviewers | map(.login) | uniqs) as $rl
        | {assignee: ($unreadable == 0 and $e != null and $e.assignee != null and (has($n.assignees; $e.assignee) | not)),
           reviewers: (if $e == null or $unreadable == 1 then [] else [$e.reviewers[] | select(has($rl; .) | not)] end)} as $m
        | {number: $number, draft: $n.draft, assignees: $n.assignees, reviewers: $n.reviewers,
           expected: $e, missing: $m,
           unexpected: {assignees: [$n.assignees[] | select($e == null or $e.assignee == null or lc != ($e.assignee | lc))],
                        reviewers: [$rl[] | select($e == null or (has($e.reviewers; .) | not))]},
           ok: (if $e == null or $unreadable == 1 then null else ($m.assignee | not) and ($m.reviewers | length == 0) end),
           errors: $errors}') || {
        pc_note verify "cannot assemble the verify document for $number"
        jq -n --argjson number "$number" --argjson e "$expect" --slurpfile errors "$PC_ERRORS" \
            '{number: $number, draft: null, assignees: [], reviewers: [], expected: $e,
              missing: {assignee: false, reviewers: []}, unexpected: {assignees: [], reviewers: []},
              ok: null, errors: $errors}'
        return 2
    }
    printf '%s\n' "$doc"
    if (( rc != 0 )); then return 2; fi
    if [[ "$(jq -r '.ok' <<<"$doc")" == false ]]; then return 3; fi
    return 0
}

pc_resolve() {
    local repo="$1" base_arg="$2" target="$3" root url parsed host path forge
    local base="" base_ref="" diff_ref="" bb me="" files="" rc=0 clone_url fetch_err diff_ok=0 ctxdir head step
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
            if clone_url=$(pc_target_url "$forge" "$host" "$target" "$url") && [[ -n "$clone_url" ]]; then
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
        *) for step in me codeowners reviewers template; do
               pc_note "$step" "forge unknown: $host is not known to gh or glab"
           done ;;
    esac
    head=$(git -C "$root" symbolic-ref --short -q HEAD 2>/dev/null) || head=""

    pc_scratch_init || return 1
    ctxdir=$PC_SCRATCH
    printf '%s' "$files" > "$ctxdir/files"
    pc_resolve_context "$forge" "$host" "$path" "$target" "$root" "$base" "$base_ref" "$me" "$ctxdir" "$diff_ok" > "$ctxdir/ctx.json"
    pc_document "$forge" "$host" "$path" "$root" "$base" "$base_ref" "$target" "$me" "$diff_ok" "$ctxdir" "$head"
}

# pc_document <forge> <host> <path> <root> <base> <base_ref> <target> <me> <diff_ok> <ctxdir> <head>
# -> the resolve document from <ctxdir>/files and <ctxdir>/ctx.json; a minimal document if assembly fails
pc_document() {
    local forge="$1" host="$2" path="$3" root="$4" base="$5" base_ref="$6" target="$7" me="$8" diff_ok="$9" w="${10}" head="${11}"
    jq -n --arg forge "$forge" --arg host "$host" --arg path "$path" --arg dir "$root" --slurpfile ctx "$w/ctx.json" \
        --arg base "$base" --arg base_ref "$base_ref" --arg target "$target" --arg me "$me" --arg head "$head" \
        --rawfile files "$w/files" --argjson diff_ok "$diff_ok" --slurpfile errors "$PC_ERRORS" '
        def nul: if . == "" then null else . end;
        {repo: {forge: $forge, host: $host, path: $path, dir: $dir,
                base: ($base | nul), base_ref: ($base_ref | nul),
                head: ($head | nul), target: ($target | nul)},
         me: (if $me == "" then null else {login: $me, source: ((if $forge == "github" then "gh" else "glab" end) + " api user")} end),
         changed_files: (if $diff_ok == 1 then [$files | split("\n")[] | select(. != "")] else null end),
         errors: $errors} + $ctx[0]' 2>/dev/null && return 0
    pc_note document "cannot assemble the resolve document"
    jq -n --arg forge "$forge" --arg host "$host" --arg path "$path" --arg dir "$root" --slurpfile errors "$PC_ERRORS" \
        '{repo: {forge: $forge, host: $host, path: $path, dir: $dir}, errors: $errors}'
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

# pc_target_url <forge> <host> <project-path> <origin-url> -> clone URL of the target project; non-zero on failure
# On GitLab an ssh origin prefers the target's ssh URL, so the fetch uses the same credentials as origin;
# the GitHub branch always uses the https clone URL (the skill never passes --target on GitHub).
pc_target_url() {
    local forge="$1" host="$2" target="$3" origin="${4:-}" enc raw ssh=false
    case "$origin" in
        ssh://*) ssh=true ;;
        *://*) ;;
        *@*:*) ssh=true ;;
    esac
    case "$forge" in
        gitlab)
            enc="${target//\//%2F}"
            raw=$(pc_cli target glab api -R "$host/$target" "projects/$enc") || return 1
            jq -r --argjson ssh "$ssh" 'if $ssh then (.ssh_url_to_repo // .http_url_to_repo // empty)
                                        else (.http_url_to_repo // empty) end' <<<"$raw" ;;
        github)
            pc_cli target gh api --hostname "$host" "repos/$target" --jq .clone_url ;;
        *) return 1 ;;
    esac
}

# pc_fetch_target_base <root> <clone-url> <base> -> fetches the base into FETCH_HEAD; fails instead of prompting
pc_fetch_target_base() {
    GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/true git -C "$1" fetch --no-tags "$2" "$3"
}

# pc_changed_files <root> <base_ref> -> paths, one per line; exit 3 when HEAD is not ahead
pc_changed_files() {
    local root="$1" ref="$2" mb count
    mb=$(git -C "$root" merge-base "$ref" HEAD 2>/dev/null) || return 1
    count=$(git -C "$root" rev-list --count "$mb..HEAD" 2>/dev/null) || return 1
    [[ "$count" -gt 0 ]] || return 3
    git -C "$root" -c core.quotepath=false diff --name-only "$mb" HEAD
}

# pc_redact: stdin -> stdout, tokens replaced by [redacted], then cut to 300 characters
pc_redact() {
    local s
    s=$(sed -E \
        -e 's/gl(pat|ptt|dt|rt)-[A-Za-z0-9_-]+/[redacted]/g' \
        -e 's/github_pat_[A-Za-z0-9_]+/[redacted]/g' \
        -e 's/gh[a-z]_[A-Za-z0-9_]+/[redacted]/g' \
        -e 's/Bearer[[:space:]]+[^[:space:]]+/[redacted]/g')
    printf '%s' "${s:0:300}"
}

# pc_cli <step> <cli> [args...] -> CLI stdout; on failure records an error row and returns its status
# With PC_CLI_TOLERATE_404=1 a failure whose stderr contains 404 records no row and returns 44.
pc_cli() {
    local step="$1" cli="$2" errf rc=0
    shift 2
    errf=$(mktemp "${TMPDIR:-/tmp}/pc-cli.XXXXXX")
    env -u GLAB_DEBUG_HTTP -u GH_DEBUG -u DEBUG "$cli" "$@" 2>"$errf" || rc=$?
    if (( rc != 0 )) && [[ "${PC_CLI_TOLERATE_404:-}" == 1 ]] && grep -q 404 "$errf"; then
        rc=44
    elif (( rc != 0 )); then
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

# Source layer: where base-ref files come from for the run. git reads <base_ref> in the local repository
# (origin/<base>, or FETCH_HEAD for a fetched --target); api reads <project>@<base> through the GitLab API.

# pc_src_init <git|api> <root> <base_ref> <host> <project> <base>
# The part of <base_ref> before ':' is the ref git reads. The working tree is compared only against the
# repository's own base, never against a fetched target.
pc_src_init() {
    PC_SRC_MODE="$1"; PC_SRC_ROOT="$2"; PC_SRC_BASE_REF="$3"
    PC_SRC_HOST="$4"; PC_SRC_PROJECT="$5"; PC_SRC_BASE="$6"
    PC_SRC_READ_REF="${3%%:*}"
    PC_SRC_LOCAL=0
    if [[ "$1" == git && -n "$PC_SRC_READ_REF" && "$PC_SRC_READ_REF" != FETCH_HEAD ]]; then PC_SRC_LOCAL=1; fi
}

# pc_src_ref -> the ref string reported for files read from the source
pc_src_ref() {
    if [[ "$PC_SRC_MODE" == api ]]; then printf 'api:%s@%s' "$PC_SRC_PROJECT" "$PC_SRC_BASE"
    else printf '%s' "$PC_SRC_BASE_REF"; fi
}

# pc_src_list <dir> [step] -> paths on the base ref, one per line; 44 when the ref or <dir> is absent, 2 on other failure
# git lists the whole tree; api lists the direct blobs of <dir>, one page of 100.
pc_src_list() {
    local dir="$1" step="${2:-template}" raw rc=0
    case "$PC_SRC_MODE" in
        git) git -C "$PC_SRC_ROOT" -c core.quotepath=false ls-tree -r --name-only "$PC_SRC_READ_REF" 2>/dev/null || return 44 ;;
        api)
            raw=$(PC_CLI_TOLERATE_404=1 pc_cli "$step" glab api -R "$PC_SRC_HOST/$PC_SRC_PROJECT" \
                "projects/${PC_SRC_PROJECT//\//%2F}/repository/tree?path=${dir//\//%2F}&ref=$PC_SRC_BASE&per_page=100") || rc=$?
            if (( rc == 44 )); then return 44; fi
            if (( rc != 0 )); then return 2; fi
            jq -r '.[] | select(.type == "blob") | .path' <<<"$raw" || return 2 ;;
    esac
}

# pc_src_read <path> [step] -> the file's text; 44 when absent on the base ref, 2 on any other failure (error row under <step>)
pc_src_read() {
    local fp="$1" step="${2:-template}" raw rc=0 enc
    case "$PC_SRC_MODE" in
        git)
            git -C "$PC_SRC_ROOT" cat-file -e "$PC_SRC_READ_REF:$fp" 2>/dev/null || return 44
            git -C "$PC_SRC_ROOT" show "$PC_SRC_READ_REF:$fp" 2>/dev/null \
                || { pc_note "$step" "cannot read $fp at $PC_SRC_READ_REF"; return 2; } ;;
        api)
            enc=$(jq -rn --arg p "$fp" '$p | @uri')
            raw=$(PC_CLI_TOLERATE_404=1 pc_cli "$step" glab api -R "$PC_SRC_HOST/$PC_SRC_PROJECT" \
                "projects/${PC_SRC_PROJECT//\//%2F}/repository/files/$enc?ref=$PC_SRC_BASE") || rc=$?
            if (( rc == 44 )); then return 44; fi
            if (( rc != 0 )); then return 2; fi
            jq -r '.content // empty' <<<"$raw" | base64 --decode 2>/dev/null || true
            return 0 ;;
    esac
}

# pc_src_worktree_only <path>... -> true when one of the paths is in the working tree; callers pass only paths absent on the local base ref
pc_src_worktree_only() {
    local p found=1
    (( PC_SRC_LOCAL )) || return 1
    for p in "$@"; do
        if [[ -f "$PC_SRC_ROOT/$p" ]]; then found=0; fi
    done
    return "$found"
}

# pc_codeowners_locations <forge> -> ordered candidate paths, one per line
pc_codeowners_locations() {
    case "$1" in
        github) printf '%s\n' .github/CODEOWNERS CODEOWNERS docs/CODEOWNERS ;;
        gitlab) printf '%s\n' CODEOWNERS docs/CODEOWNERS .gitlab/CODEOWNERS ;;
        *) return 1 ;;
    esac
}

# pc_codeowners_find <forge> -> path of the first location present on the source (an empty file counts as present);
# exit 1 when none is, with worktree_only on stderr if the working tree has one; exit 2 on a read failure.
# Sets PC_FILE_BODY to the file's text; call without a subshell to keep it.
pc_codeowners_find() {
    local forge="$1" loc body rc
    local -a locs=()
    PC_FILE_BODY=""
    while IFS= read -r loc; do locs+=("$loc"); done < <(pc_codeowners_locations "$forge")
    (( ${#locs[@]} )) || return 1
    for loc in "${locs[@]}"; do
        rc=0
        body=$(pc_src_read "$loc" codeowners && printf x) || rc=$?
        if (( rc == 44 )); then continue; fi
        if (( rc != 0 )); then return 2; fi
        PC_FILE_BODY=${body%x}
        printf '%s\n' "$loc"
        return 0
    done
    if pc_src_worktree_only "${locs[@]}"; then echo worktree_only >&2; fi
    return 1
}

# pc_codeowners_parse <forge> -> JSON {sections, entries, invalid_lines}; CODEOWNERS text on stdin
pc_codeowners_parse() {
    local forge="$1" line text n=0 tok pat i found lname lc
    local s_name=("Code Owners") s_lc=("code owners") s_opt=(1) s_appr=(1) s_def=("") s_line=(0)
    local cur=0 entries="" invalid="" optional appr defaults rest owners exclusion bad secs=""
    local -a toks
    local esc='\ ' masked tmp rc=0
    local hdr_re='^(\^?)\[([^]]+)\](\[([0-9]+)\])?([[:space:]].*)?$'
    local had_noglob=0
    case "$-" in *f*) had_noglob=1 ;; esac
    set -f
    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n+1))
        line="${line%$'\r'}"
        text="${line#"${line%%[![:space:]]*}"}"
        text="${text%"${text##*[![:space:]]}"}"
        if [[ -z "$text" || "$text" == \#* ]]; then continue; fi
        if [[ "$forge" == github ]]; then
            text="${text%%[[:space:]]#*}"
            text="${text%"${text##*[![:space:]]}"}"
        fi
        if [[ "$text" =~ $hdr_re ]]; then
            if [[ "$forge" == github ]]; then
                invalid+="$n"$'\t'"sections are not supported on GitHub"$'\t'"$text"$'\n'
                continue
            fi
            optional=0
            if [[ -n "${BASH_REMATCH[1]}" ]]; then optional=1; fi
            lname="${BASH_REMATCH[2]}"
            appr="${BASH_REMATCH[4]}"
            rest="${BASH_REMATCH[5]}"
            defaults=""
            for tok in $rest; do
                if [[ "$tok" == "#" ]]; then continue; fi
                defaults+="${defaults:+ }$tok"
            done
            lc=$(printf '%s' "$lname" | tr '[:upper:]' '[:lower:]')
            found=-1
            for ((i=0; i<${#s_name[@]}; i++)); do
                if [[ "${s_lc[i]}" == "$lc" ]]; then
                    found=$i; break
                fi
            done
            if (( found < 0 )); then
                s_name+=("$lname"); s_lc+=("$lc"); s_opt+=("$optional"); s_appr+=("${appr:-1}")
                s_def+=("$defaults"); s_line+=("$n")
                found=$((${#s_name[@]}-1))
            else
                if (( optional == 0 )); then s_opt[found]=0; fi
                if [[ -n "$appr" ]]; then s_appr[found]="$appr"; fi
                if [[ -n "$defaults" ]]; then s_def[found]="$defaults"; fi
            fi
            cur=$found
            continue
        fi
        if [[ "$forge" == gitlab ]]; then
            masked="${text//"$esc"/$'\001'}"
            toks=($masked)
        else
            toks=($text)
        fi
        pat="${toks[0]//$'\001'/$esc}"
        if [[ "$forge" == github ]] && [[ "$pat" == *\[* || "$pat" == *\\* || "$pat" == !* ]]; then
            invalid+="$n"$'\t'"unsupported on GitHub"$'\t'"$text"$'\n'
            continue
        fi
        exclusion=0
        if [[ "$forge" == gitlab && "$pat" == !* ]]; then exclusion=1; pat="${pat#!}"; fi
        owners=""; bad=0
        for ((i=1; i<${#toks[@]}; i++)); do
            tok="${toks[i]}"
            if [[ "$forge" == gitlab ]]; then
                if [[ "$tok" == "#" ]]; then continue; fi
                if [[ "$tok" == @* || "$tok" == *@*.* ]]; then owners+="${owners:+ }$tok"; else bad=1; fi
            else
                owners+="${owners:+ }$tok"
            fi
        done
        if (( bad )); then
            invalid+="$n"$'\t'"not an owner token"$'\t'"$text"$'\n'
            continue
        fi
        if [[ "$forge" == gitlab ]]; then
            if (( exclusion )); then
                owners=""
            elif [[ -z "$owners" ]]; then
                owners="${s_def[cur]}"
                if [[ -z "$owners" ]]; then
                    invalid+="$n"$'\t'"no owners and no section default"$'\t'"$text"$'\n'
                    continue
                fi
            fi
        fi
        entries+="$cur"$'\t'"$n"$'\t'"$pat"$'\t'"$owners"$'\t'"$exclusion"$'\n'
    done
    if (( ! had_noglob )); then set +f; fi
    for ((i=0; i<${#s_name[@]}; i++)); do
        secs+="${s_name[i]}"$'\t'"${s_opt[i]}"$'\t'"${s_appr[i]}"$'\t'"${s_def[i]}"$'\t'"${s_line[i]}"$'\n'
    done
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/pc-parse.XXXXXX") || return 1
    printf '%s' "$secs" > "$tmp/secs"
    printf '%s' "$entries" > "$tmp/entries"
    printf '%s' "$invalid" > "$tmp/invalid"
    jq -n --rawfile secs "$tmp/secs" --rawfile entries "$tmp/entries" --rawfile invalid "$tmp/invalid" '
        def rows($s): [$s | split("\n")[] | select(. != "") | split("\t")];
        def words: if . == "" then [] else split(" ") end;
        (rows($secs)) as $S
        | {sections: [$S[] | {name: .[0], optional: (.[1] == "1"), approvals: (.[2] | tonumber),
                              defaults: (.[3] | words), line: (.[4] | tonumber)}],
           entries: [rows($entries)[] | {section: $S[.[0] | tonumber][0], line: (.[1] | tonumber),
                                         pattern: .[2], owners: (.[3] | words), exclusion: (.[4] == "1")}],
           invalid_lines: [rows($invalid)[] | {line: (.[0] | tonumber), text: (.[2:] | join("\t")), reason: .[1]}]}' || rc=$?
    rm -rf "$tmp"
    return "$rc"
}

# pc_scratch_init -> ensures $PC_SCRATCH is a throwaway git repository under TMPDIR
pc_scratch_init() {
    if [[ -n "${PC_SCRATCH:-}" && -d "$PC_SCRATCH/.git" ]]; then return 0; fi
    PC_SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/pc-scratch.XXXXXX") || return 1
    git init -q "$PC_SCRATCH" || return 1
    git -C "$PC_SCRATCH" config core.ignorecase false || return 1
    mkdir -p "$PC_SCRATCH/.git/info"
    export PC_SCRATCH
}

# pc_match_pattern <pattern> -> changed paths (stdin, one per line) that the pattern matches, in input order
# A pattern with a slash whose last segment is a single-star glob (docs/*, docs/*.md) owns direct
# children only, as both forges document; git's parent-directory rule would also match nested files.
pc_match_pattern() {
    local pattern="$1" paths rel depth=-1
    pc_scratch_init || return 1
    paths=$(cat)
    [[ -n "$paths" ]] || return 0
    rel="${pattern#/}"
    if [[ "$pattern" == */* && "$pattern" != */ && "$pattern" != *'**'* && "${rel##*/}" == *'*'* ]]; then
        local slashes="${rel//[!\/]/}"
        depth=${#slashes}
    fi
    if [[ "$pattern" == \#* ]]; then pattern="\\$pattern"; fi
    printf '%s\n' "$pattern" > "$PC_SCRATCH/.git/info/exclude"
    printf '%s\n' "$paths" | tr '\n' '\0' \
        | git -C "$PC_SCRATCH" -c core.excludesFile=/dev/null check-ignore --no-index -z --stdin \
        | tr '\0' '\n' \
        | awk -F/ -v d="$depth" 'd < 0 || NF - 1 == d'
    return 0
}

# pc_codeowners_match <forge> <parsed-json-file> <changed-files-file> -> JSON rows {file,section,pattern,line,owners,excluded}
pc_codeowners_match() {
    local forge="$1" parsed="$2" changed="$3" table matched next
    local sec line pat owners exc had_noglob=0
    case "$-" in *f*) had_noglob=1 ;; esac
    set -f
    pc_scratch_init || return 1
    table=$(mktemp "$PC_SCRATCH/winners.XXXXXX")
    matched=$(mktemp "$PC_SCRATCH/matched.XXXXXX")
    next=$(mktemp "$PC_SCRATCH/next.XXXXXX")
    while IFS=$'\t' read -r sec line pat owners exc; do
        pc_match_pattern "$pat" < "$changed" > "$matched"
        [[ -s "$matched" ]] || continue
        if [[ "$exc" == true ]]; then owners='[]'; fi
        A_SEC="$sec" A_LINE="$line" A_PAT="$pat" A_OWN="$owners" A_EXC="$exc" \
        awk -F'\t' -v OFS='\t' '
            FILENAME == ARGV[1] { if ($0 != "" && !($0 in m)) { m[$0] = 1; ord[++n] = $0 } next }
            {
                if (($1 in m) && $2 == ENVIRON["A_SEC"]) {
                    seen[$1] = 1
                    if ($6 != "true") { $3 = ENVIRON["A_LINE"]; $4 = ENVIRON["A_PAT"]; $5 = ENVIRON["A_OWN"]; $6 = ENVIRON["A_EXC"] }
                }
                print
            }
            END {
                for (i = 1; i <= n; i++) if (!(ord[i] in seen))
                    print ord[i], ENVIRON["A_SEC"], ENVIRON["A_LINE"], ENVIRON["A_PAT"], ENVIRON["A_OWN"], ENVIRON["A_EXC"]
            }' "$matched" "$table" > "$next"
        cp "$next" "$table"
    done < <(jq -r '. as $d | $d.sections[].name as $s | $d.entries[] | select(.section == $s)
        | [.section, (.line | tostring), .pattern, (.owners | tojson), (.exclusion | tostring)] | join("\t")' "$parsed")
    jq -nR '[inputs | split("\t") | {file: .[0], section: .[1], pattern: .[3], line: (.[2] | tonumber),
        owners: (.[4] | fromjson), excluded: (.[5] == "true")}]' < "$table"
    rm -f "$table" "$matched" "$next"
    if (( ! had_noglob )); then set +f; fi
    return 0
}

# pc_classify_token <forge> <token> -> user|group|team|role|email|bot
pc_classify_token() {
    local forge="$1" tok="$2"
    case "$tok" in
        *\[bot\]) printf 'bot' ;;
        @@*) printf 'role' ;;
        ?*@*) printf 'email' ;;
        @*/*) if [[ "$forge" == gitlab ]]; then printf 'group'; else printf 'team'; fi ;;
        @*) printf 'user' ;;
        *) printf 'user' ;;
    esac
}

# pc_members_pages <host> <project> <api-path> -> member objects, one compact JSON per line; non-zero on failure
pc_members_pages() {
    local host="$1" project="$2" api="$3" page=1 out n
    while :; do
        out=$(pc_cli expand glab api -R "$host/$project" "$api?per_page=100&page=$page") || return 1
        jq -c '.[]' <<<"$out" || return 1
        n=$(jq 'length' <<<"$out") || return 1
        if (( n < 100 )); then break; fi
        page=$((page+1))
    done
    return 0
}

# pc_expand_group <host> <project> <group-path> -> usernames, one per line
pc_expand_group() {
    local rows
    rows=$(pc_members_pages "$1" "$2" "groups/${3//\//%2F}/members/all") || return 1
    jq -r '.username' <<<"$rows"
}

# pc_expand_role <host> <project> <role> -> usernames at or above the role's access level; 2 for an unknown role
pc_expand_role() {
    local level rows
    case "$3" in
        owner|owners) level=50 ;;
        maintainer|maintainers) level=40 ;;
        developer|developers) level=30 ;;
        *) return 2 ;;
    esac
    rows=$(pc_project_members "$1" "$2") || return 1
    jq -r --argjson t "$level" 'select(.access_level >= $t) | .username' <<<"$rows"
}

# pc_project_members <host> <project> -> member objects, fetched once per run and cached in $PC_SCRATCH; non-zero on failure
pc_project_members() {
    local rows
    pc_scratch_init || return 1
    if [[ -f "$PC_SCRATCH/members.failed" ]]; then return 1; fi
    if [[ ! -f "$PC_SCRATCH/members.json" ]]; then
        rows=$(pc_members_pages "$1" "$2" "projects/${2//\//%2F}/members/all") \
            || { : > "$PC_SCRATCH/members.failed"; return 1; }
        printf '%s\n' "$rows" > "$PC_SCRATCH/members.json"
    fi
    cat "$PC_SCRATCH/members.json"
}

# pc_eligibility <forge> <host> <project> <login> -> eligible|ineligible|unknown
pc_eligibility() {
    local forge="$1" host="$2" project="$3" login="$4" rc=0 rows name
    pc_scratch_init || { printf 'unknown'; return 0; }
    case "$forge" in
        gitlab)
            if [[ ! -f "$PC_SCRATCH/members" ]]; then
                rows=$(pc_project_members "$host" "$project") || { printf 'unknown'; return 0; }
                jq -r '.username' <<<"$rows" | tr '[:upper:]' '[:lower:]' > "$PC_SCRATCH/members"
            fi
            name=$(printf '%s' "$login" | tr '[:upper:]' '[:lower:]')
            if grep -Fxq -- "$name" "$PC_SCRATCH/members"; then printf 'eligible'; else printf 'ineligible'; fi ;;
        github)
            PC_CLI_TOLERATE_404=1 pc_cli eligibility gh api --hostname "$host" \
                "repos/$project/collaborators/$login" >/dev/null || rc=$?
            case "$rc" in
                0) printf 'eligible' ;;
                44) printf 'ineligible' ;;
                *) printf 'unknown' ;;
            esac ;;
        *) printf 'unknown' ;;
    esac
    return 0
}

# pc_reviewers_from_matches <forge> <host> <project> <me> <matches-json-file> -> {reviewers, unresolved, blocked}
pc_reviewers_from_matches() {
    local forge="$1" host="$2" project="$3" me="$4" matches="$5"
    local tok kind name names kept n res unres elig login e blocked=0 reason rc
    pc_scratch_init || return 1
    res=$(mktemp "$PC_SCRATCH/res.XXXXXX")
    unres=$(mktemp "$PC_SCRATCH/unres.XXXXXX")
    elig=$(mktemp "$PC_SCRATCH/elig.XXXXXX")
    while IFS= read -r tok; do
        [[ -n "$tok" ]] || continue
        kind=$(pc_classify_token "$forge" "$tok")
        names=""; reason=""; rc=0
        case "$kind" in
            email) reason="email owners cannot be requested as reviewers" ;;
            bot) reason="bot accounts cannot be requested as reviewers" ;;
            team) printf '%s\t%s\tteam\t\n' "$tok" "${tok#@}" >> "$res"; continue ;;
            user) names="${tok#@}" ;;
            group) names=$(pc_expand_group "$host" "$project" "${tok#@}") || rc=1 ;;
            role)
                if [[ "$forge" != gitlab ]]; then
                    reason="roles are not supported on GitHub"
                    jq -nc --arg token "$tok" --arg reason "$reason" '{token: $token, reason: $reason}' >> "$unres"
                    continue
                fi
                names=$(pc_expand_role "$host" "$project" "${tok#@@}") || rc=$?
                if (( rc == 2 )); then reason="unknown role"; rc=0; fi ;;
        esac
        if [[ -n "$reason" ]]; then
            jq -nc --arg token "$tok" --arg reason "$reason" '{token: $token, reason: $reason}' >> "$unres"
            continue
        fi
        if (( rc != 0 )); then
            blocked=1
            jq -nc --arg token "$tok" '{token: $token, reason: "expansion failed"}' >> "$unres"
            continue
        fi
        if [[ -z "$names" ]]; then
            jq -nc --arg token "$tok" '{token: $token, reason: "expansion returned no members"}' >> "$unres"
            continue
        fi
        kept=$(ME="$me" awk 'BEGIN { me = tolower(ENVIRON["ME"]) } $0 != "" && tolower($0) != me' <<<"$names")
        n=0
        if [[ -n "$kept" ]]; then n=$(printf '%s\n' "$kept" | wc -l | tr -d ' '); fi
        e=""
        if [[ "$kind" != user ]]; then e="$n"; fi
        while IFS= read -r name; do
            [[ -n "$name" ]] || continue
            printf '%s\t%s\tuser\t%s\n' "$tok" "$name" "$e"
        done <<<"$kept" >> "$res"
    done < <(jq -r '[.[] | select(.excluded | not) | .owners[]] | unique | .[]' "$matches")
    while IFS= read -r login; do
        [[ -n "$login" ]] || continue
        e=$(pc_eligibility "$forge" "$host" "$project" "$login")
        if [[ "$e" == unknown ]]; then blocked=1; fi
        printf '%s\t%s\n' "$login" "$e" >> "$elig"
    done < <(awk -F'\t' '$3 == "user" && !seen[tolower($2)]++ { print $2 }' "$res")
    jq -n --rawfile res "$res" --rawfile elig "$elig" --slurpfile un "$unres" --slurpfile m "$matches" \
        --argjson blocked "$blocked" '
        def lines($s): [$s | split("\n")[] | select(. != "") | split("\t")];
        (reduce lines($elig)[] as $r ({}; .[$r[0] | ascii_downcase] = $r[1])) as $el
        | [lines($res)[] | {token: .[0], login: .[1], kind: .[2], expanded: (.[3] // "")}] as $rows
        | (reduce ($m[0][] | select(.excluded | not)) as $x ({};
              reduce $x.owners[] as $o (.; .[$o] += [{section: $x.section, pattern: $x.pattern}]))
           | map_values(unique)) as $src
        | def sources($r): ($src[$r.token] // [])
              | map({kind: "codeowners", section, pattern, token: $r.token}
                    + (if $r.expanded == "" then {} else {expanded: ($r.expanded | tonumber)} end));
        {reviewers: ($rows | group_by(.login | ascii_downcase)
            | map({login: .[0].login, kind: .[0].kind,
                   eligibility: (if .[0].kind == "team" then "team" else $el[.[0].login | ascii_downcase] end),
                   sources: (map(sources(.)) | add)})),
         unresolved: $un,
         blocked: $blocked == 1}'
    rm -f "$res" "$unres" "$elig"
}

# pc_history <forge> <host> <project> <me> -> JSON {sampled,state,threshold,candidates}; returns 1 on CLI failure
# Candidates only: eligibility is applied by the caller. Bots and <me> are excluded, ignoring case.
pc_history() {
    local forge="$1" host="$2" project="$3" me="$4" raw enc
    case "$forge" in
        github) raw=$(pc_cli history gh pr list -R "$host/$project" --state merged --limit 20 --json reviews) || return 1 ;;
        gitlab) enc=$(jq -rn --arg p "$project" '$p | @uri')
                raw=$(pc_cli history glab api -R "$host/$project" \
                    "projects/$enc/merge_requests?state=merged&order_by=merged_at&sort=desc&per_page=20") || return 1 ;;
        *) return 1 ;;
    esac
    jq -c --arg forge "$forge" --arg me "$me" '
        length as $n
        | (($n + 1) / 2 | floor) as $t
        | [.[] | (if $forge == "github" then [.reviews[]? | .author.login // empty]
                  else [.reviewers[]? | .username // empty] end)
              | map(select(if $forge == "github" then endswith("[bot]") | not else true end))
              | map(select($me == "" or (ascii_downcase != ($me | ascii_downcase))))
              | unique_by(ascii_downcase) | .[]]
        | group_by(ascii_downcase)
        | map({login: .[0], count: length})
        | sort_by(-.count, .login)
        | map(. + {suggested: (.count >= $t)}) as $c
        | {sampled: $n, state: "merged", threshold: $t, candidates: $c}' <<<"$raw"
}

# pc_template_emit <status> <path> <ref> <worktree_only> <alternatives json>; template text on stdin -> template JSON
# An empty <path> means no template: body is null. Quick-action lines are split by command.
pc_template_emit() {
    jq -Rsc --arg status "$1" --arg path "$2" --arg ref "$3" --argjson wt "$4" --argjson alts "$5" '
        def dropped: ["/assign", "/unassign", "/reassign", "/reviewer", "/assign_reviewer", "/unassign_reviewer",
                      "/reassign_reviewer", "/request_review"];
        def qa: test("^\\s*/");
        def cmd: [scan("\\S+")][0];
        def isdropped: . as $l | ($l | cmd) as $c | dropped | index($c) != null;
        (gsub("\r"; "") | split("\n")) as $lines
        | {status: $status,
           path: (if $path == "" then null else $path end),
           ref: $ref,
           worktree_only: $wt,
           alternatives: $alts,
           quick_actions: (if $path == "" then [] else [$lines[] | select(qa and (isdropped | not))] end),
           quick_actions_dropped: (if $path == "" then [] else [$lines[] | select(qa and isdropped)] end),
           body: (if $path == "" then null
                  else [$lines[] | select((qa | not) or (isdropped | not))] | join("\n") end)}'
}

# pc_template_choose <default path or empty> <alternatives json> -> "status<TAB>path"
pc_template_choose() {
    local def="$1" alts="$2" n
    n=$(jq length <<<"$alts")
    if [[ -n "$def" ]]; then printf 'ok\t%s\n' "$def"
    elif (( n == 1 )); then printf 'ok\t%s\n' "$(jq -r '.[0]' <<<"$alts")"
    elif (( n >= 2 )); then printf 'choose\t\n'
    else printf 'missing\t\n'; fi
}

# pc_template_match <forge> -> {default, alternatives} for the paths on stdin; file and directory names match ignoring case
pc_template_match() {
    jq -nRc --arg forge "$1" '
        [inputs | select(. != "")] as $paths
        | (if $forge == "github"
           then [".github/pull_request_template.md", "pull_request_template.md", "docs/pull_request_template.md"]
           else [".gitlab/merge_request_templates/default.md"] end) as $locs
        | (if $forge == "github" then "^\\.github/pull_request_template/[^/]+\\.md$"
           else "^\\.gitlab/merge_request_templates/[^/]+\\.md$" end) as $dir
        | ([$locs[] as $l | ($paths | map(select(ascii_downcase == $l)) | sort | .[0]) | select(. != null)] | .[0]) as $dflt
        | {default: $dflt,
           alternatives: ($paths | map(select((ascii_downcase | test($dir)) and . != $dflt)) | sort)}'
}

# pc_template_worktree <forge> -> template paths in the working tree, one per line
pc_template_worktree() {
    local root="$PC_SRC_ROOT" f
    {
        if [[ "$1" == github ]]; then
            find "$root" "$root/docs" -maxdepth 1 -type f || true
            find "$root/.github" -maxdepth 2 -type f || true
        else
            find "$root/.gitlab" -maxdepth 2 -type f || true
        fi
    } 2>/dev/null | while IFS= read -r f; do printf '%s\n' "${f#"$root"/}"; done \
        | pc_template_match "$1" | jq -r '(.default // empty), .alternatives[]'
}

# pc_template_find <forge> -> template JSON read from the source; returns 2 when a listing or read fails
# The api source lists only <dir>, which holds every GitLab candidate; the api source is GitLab-only.
pc_template_find() {
    local forge="$1" dir=.gitlab/merge_request_templates listing rc=0 info def alts choice status path wt=false body="" f
    local -a cands=()
    listing=$(pc_src_list "$dir" template) || rc=$?
    if (( rc != 0 && rc != 44 )); then return 2; fi
    info=$(printf '%s\n' "$listing" | pc_template_match "$forge")
    def=$(jq -r '.default // empty' <<<"$info")
    alts=$(jq -c .alternatives <<<"$info")
    choice=$(pc_template_choose "$def" "$alts")
    status=${choice%%$'\t'*}; path=${choice#*$'\t'}
    if [[ -n "$path" ]]; then
        rc=0; body=$(pc_src_read "$path" template && printf x) || rc=$?
        if (( rc != 0 )); then return 2; fi
        body=${body%x}
    elif [[ "$status" == missing ]]; then
        while IFS= read -r f; do cands+=("$f"); done < <(pc_template_worktree "$forge")
        if (( ${#cands[@]} )) && pc_src_worktree_only "${cands[@]}"; then wt=true; fi
    fi
    printf '%s' "$body" | pc_template_emit "$status" "$path" "$(pc_src_ref)" "$wt" "$alts"
}

# pc_resolve_context <forge> <host> <path> <target> <root> <base> <base_ref> <me> <workdir> <diff_ok> -> JSON of
# codeowners, reviewers, reviewers_source, history, unresolved and template. <workdir>/files holds the changed
# paths; <diff_ok> is 0 when the diff was unavailable, which blocks matching, expansion and history.
# Every lookup names the target project when one is given.
pc_resolve_context() {
    local forge="$1" host="$2" path="$3" target="$4" root="$5" base="$6" base_ref="$7" me="$8" w="$9" diff_ok="${10}"
    local proj="${target:-$path}" co_status=missing co_path="" co_ref co_wt=false
    local text="" have=0 rc=0 blocked=0 source=none login cnt e n=0 has_eligible=0 known=1
    [[ "$forge" == github || "$forge" == gitlab ]] || known=0
    if [[ -n "$target" && "$forge" == gitlab ]]; then
        pc_src_init api "$root" "$base_ref" "$host" "$proj" "$base"
    else
        pc_src_init git "$root" "$base_ref" "$host" "$proj" "$base"
    fi
    co_ref=$(pc_src_ref)
    printf '{"sections":[],"entries":[],"invalid_lines":[]}' > "$w/parsed.json"
    printf '[]' > "$w/matches.json"
    printf '{"reviewers":[],"unresolved":[],"blocked":false}' > "$w/rv.json"
    printf 'null' > "$w/hist.json"
    : > "$w/hrows"

    if (( known == 0 )) || [[ -z "$co_ref" ]]; then
        co_status=error
    else
        pc_codeowners_find "$forge" > "$w/co_path" 2> "$w/err" || rc=$?
        co_path=$(<"$w/co_path")
        case "$rc" in
            0) text="$PC_FILE_BODY"; have=1; co_status=ok ;;
            1) co_status=missing
               if grep -q worktree_only "$w/err"; then co_wt=true; fi ;;
            *) co_status=error ;;
        esac
    fi
    if [[ "$co_status" != ok ]]; then co_path=""; fi

    if (( have )); then
        printf '%s' "$text" | pc_codeowners_parse "$forge" > "$w/parsed.json"
        if (( diff_ok )); then pc_codeowners_match "$forge" "$w/parsed.json" "$w/files" > "$w/matches.json"; fi
    fi

    if (( known == 0 )) || [[ -z "$me" || "$co_status" == error ]] || (( diff_ok == 0 )); then
        blocked=1
    else
        if [[ "$co_status" == ok ]]; then
            pc_reviewers_from_matches "$forge" "$host" "$proj" "$me" "$w/matches.json" > "$w/rv.json" || blocked=1
            if (( blocked == 0 )) && [[ "$(jq -r .blocked "$w/rv.json")" == true ]]; then blocked=1; fi
            has_eligible=$(jq '[.reviewers[] | select(.eligibility == "eligible" or .eligibility == "team")] | length' "$w/rv.json")
        fi
        if (( blocked == 0 && has_eligible > 0 )); then
            source=codeowners
        elif (( blocked == 0 )); then
            if pc_history "$forge" "$host" "$proj" "$me" > "$w/hist.json"; then
                while IFS=$'\t' read -r login cnt; do
                    [[ -n "$login" ]] || continue
                    e=$(pc_eligibility "$forge" "$host" "$proj" "$login")
                    if [[ "$e" == unknown ]]; then blocked=1; break; fi
                    if [[ "$e" == eligible ]]; then n=$((n+1)); fi
                    printf '%s\t%s\t%s\n' "$login" "$e" "$cnt" >> "$w/hrows"
                done < <(jq -r --slurpfile rv "$w/rv.json" '
                    (($rv[0].reviewers // []) | map(.login | ascii_downcase)) as $have
                    | .candidates[] | select(.suggested and ((.login | ascii_downcase) as $l | $have | index($l) | not))
                    | [.login, (.count | tostring)] | @tsv' "$w/hist.json")
                if (( blocked == 0 && n > 0 )); then source=history; fi
            else
                printf 'null' > "$w/hist.json"; blocked=1
            fi
        fi
    fi
    if (( blocked )); then source=blocked; fi

    if (( known == 0 )) || [[ -z "$base" ]]; then
        pc_template_emit missing "" "$base_ref" false '[]' </dev/null > "$w/tpl.json"
    elif [[ -z "$co_ref" ]]; then
        pc_template_emit missing "" "" false '[]' </dev/null > "$w/tpl.json"
    else
        pc_template_find "$forge" > "$w/tpl.json" \
            || pc_template_emit missing "" "$co_ref" false '[]' </dev/null > "$w/tpl.json"
    fi

    jq -n --arg path "$co_path" --arg ref "$co_ref" --arg status "$co_status" --argjson wt "$co_wt" \
        --arg source "$source" --argjson blocked "$blocked" \
        --slurpfile p "$w/parsed.json" --slurpfile m "$w/matches.json" --slurpfile rv "$w/rv.json" \
        --slurpfile hist "$w/hist.json" --slurpfile tpl "$w/tpl.json" --rawfile hrows "$w/hrows" '
        $rv[0] as $r
        | [$hrows | split("\n")[] | select(. != "") | split("\t")
           | {login: .[0], kind: "user", eligibility: .[1], sources: [{kind: "history", count: (.[2] | tonumber)}]}] as $h
        | ($r.unresolved | map(.token)) as $seen
        | ([$r.reviewers[] | select(.eligibility == "unknown") | .sources[].token] | unique
           | map(select(. as $t | $seen | index($t) | not) | {token: ., reason: "eligibility unknown"})) as $unk
        | {codeowners: {path: (if $path == "" then null else $path end),
                        ref: (if $ref == "" then null else $ref end),
                        status: $status, worktree_only: $wt,
                        sections: $p[0].sections, matches: $m[0], invalid_lines: $p[0].invalid_lines},
           reviewers: (if $blocked == 1 then [] else $r.reviewers + $h end),
           reviewers_source: $source,
           history: $hist[0],
           unresolved: ($r.unresolved + (if $blocked == 1 then $unk else [] end)),
           template: $tpl[0]}'
}

if [[ -z "${PR_CONTEXT_LIB:-}" ]]; then
    trap 'rm -f "${PC_ERRORS:-}"; rm -rf "${PC_SCRATCH:-}"' EXIT
    pc_main "$@"
fi
