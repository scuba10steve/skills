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

us_source_is_pack() {
    local s lower
    s="$1"
    [[ -n "$s" ]] || return 1
    [[ -n "${UPDATE_REMOTE:-}" && "$s" == "$UPDATE_REMOTE" ]] && return 0
    lower=$(printf '%s' "$s" | tr '[:upper:]' '[:lower:]')
    lower="${lower%/}"
    lower="${lower%.git}"
    case "$lower" in
        scuba10steve/skills|git@github.com:scuba10steve/skills) return 0 ;;
        http://github.com/scuba10steve/skills|https://github.com/scuba10steve/skills) return 0 ;;
        ssh://git@github.com/scuba10steve/skills|ssh://github.com/scuba10steve/skills) return 0 ;;
        git://github.com/scuba10steve/skills) return 0 ;;
    esac
    return 1
}

us_commands() {
    local harness="$1"
    shift
    case "$harness" in
        claude) set -- "claude plugin marketplace update scuba10steve" "claude plugin update skills@scuba10steve --scope user" ;;
        duo) set -- "duo plugin marketplace update scuba10steve" "duo plugin update skills@scuba10steve" ;;
        codex) set -- "codex plugin marketplace upgrade scuba10steve" ;;
        gemini) set -- "yes | gemini extensions update skills" ;;
        *) set -- ;;
    esac
    if (( $# )); then
        printf '%s\n' "$@" | jq -Rnc '[inputs]'
    else
        echo '[]'
    fi
}

us_read_claude() {
    local plug="$HOME/.claude/plugins/installed_plugins.json"
    local mk="$HOME/.claude/plugins/known_marketplaces.json"
    local key="skills@scuba10steve" msrc="null" rows
    [[ -f "$plug" ]] || return 0
    if ! jq -e . "$plug" >/dev/null 2>&1; then
        us_err "cannot parse $plug"
        return 0
    fi
    if ! jq -e --arg k "$key" '
        (.plugins | type) == "object" and
        (.plugins[$k] as $e | $e == null or
          (($e | type) == "array" and all($e[]; (.scope | type) == "string" and (.version | type) == "string")))' \
        "$plug" >/dev/null 2>&1; then
        us_err "unexpected shape in $plug"
        return 0
    fi
    if [[ -f "$mk" ]]; then
        if jq -e . "$mk" >/dev/null 2>&1; then
            msrc=$(jq -c '.scuba10steve.source // null' "$mk" 2>/dev/null) || msrc="null"
            [[ -n "$msrc" ]] || msrc="null"
        else
            us_err "cannot parse $mk"
        fi
    fi
    rows=$(jq -c --arg k "$key" --argjson m "$msrc" '
        (.plugins[$k] // [])[] |
        {harness: "claude", method: "plugin", scopes: [.scope], version: .version,
         revision: (.gitCommitSha // null),
         ref: ($m | if type == "object" then (.ref // null) else null end),
         source: ($m | if type == "object" then (.url // .repo // .path // null)
                       elif type == "string" then . else null end),
         has_source: ($m != null), mixed: false}' "$plug" 2>/dev/null) || {
        us_err "cannot read installs from $plug"
        return 0
    }
    [[ -z "$rows" ]] || printf '%s\n' "$rows"
}

us_read_duo() {
    local plug="$HOME/.gitlab/duo/installed_plugins.json"
    local mk="$HOME/.gitlab/duo/known_marketplaces.json"
    local key="skills@scuba10steve" msrc="null" rows
    [[ -f "$plug" ]] || return 0
    if ! jq -e . "$plug" >/dev/null 2>&1; then
        us_err "cannot parse $plug"
        return 0
    fi
    if ! jq -e --arg k "$key" '
        (.plugins | type) == "object" and
        (.plugins[$k] as $e | $e == null or
          (($e | type) == "array" and all($e[]; (.scope | type) == "string" and (.version | type) == "string")))' \
        "$plug" >/dev/null 2>&1; then
        us_err "unexpected shape in $plug"
        return 0
    fi
    if [[ -f "$mk" ]]; then
        if jq -e . "$mk" >/dev/null 2>&1; then
            msrc=$(jq -c '.scuba10steve.source // null' "$mk" 2>/dev/null) || msrc="null"
            [[ -n "$msrc" ]] || msrc="null"
        else
            us_err "cannot parse $mk"
        fi
    fi
    rows=$(jq -c --arg k "$key" --argjson m "$msrc" '
        (.plugins[$k] // []) as $e |
        if ($e | length) == 0 then empty else
          ($e | sort_by(.version | split(".") | map(tonumber? // 0)) | .[0]) as $lo |
          {harness: "duo", method: "plugin", scopes: [$e[].scope], version: $lo.version,
           revision: ($lo.installedRevision // null),
           ref: ($m | if type == "object" then (.ref // null) else null end),
           source: ($m | if type == "object" then (.url // .repo // .path // null)
                         elif type == "string" then . else null end),
           has_source: ($m != null),
           mixed: ((($e | map(.version) | unique | length) > 1) or (($e | map(.installedRevision) | unique | length) > 1))}
        end' "$plug" 2>/dev/null) || {
        us_err "cannot read installs from $plug"
        return 0
    }
    [[ -z "$rows" ]] || printf '%s\n' "$rows"
}

us_target_version() {
    git -C "$US_GIT" show "$1:plugin.json" 2>/dev/null | jq -r '(.version // empty) | strings' 2>/dev/null
}

us_commit_list() {
    git -C "$US_GIT" log -z --reverse --format='%H%x00%s' "$1" -- 2>/dev/null |
        jq -Rsc '[split("\u0000")[:-1] | . as $p | range(0; length; 2) | {sha: ($p[.] | .[0:7]), subject: $p[. + 1]}] | .[:50]'
}

us_classify() {
    local raw harness method version revision ref source has_source user_scope
    local tracking="other" target="" target_sha="" target_version="" gate="" state="unknown"
    local wu="false" preview="none" notes="" commits="[]" count=0 manual="" rev_full="" cmds="[]"
    raw=$(cat)
    harness=$(printf '%s' "$raw" | jq -r '.harness // empty')
    method=$(printf '%s' "$raw" | jq -r '.method // empty')
    version=$(printf '%s' "$raw" | jq -r '.version // empty')
    revision=$(printf '%s' "$raw" | jq -r '.revision // empty')
    ref=$(printf '%s' "$raw" | jq -r '.ref // empty')
    source=$(printf '%s' "$raw" | jq -r '.source // empty')
    has_source=$(printf '%s' "$raw" | jq -r '.has_source')
    user_scope=$(printf '%s' "$raw" | jq -r '.scopes == ["user"]')

    case "$method" in
        folder) gate=folder ;;
        *) case "$harness" in
               claude|duo) gate=version ;;
               codex|gemini) gate=commit ;;
           esac ;;
    esac

    if [[ "$has_source" != "true" ]]; then
        notes="${notes}no marketplace record"$'\n'
    elif ! us_source_is_pack "$source"; then
        notes="${notes}source ${source:-unknown} is not the pack's remote"$'\n'
    elif [[ -z "$ref" ]]; then
        tracking=default-branch
    elif [[ -n "$US_GIT" && "$ref" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] &&
        git -C "$US_GIT" rev-parse --verify -q "refs/tags/$ref^{commit}" >/dev/null 2>&1; then
        tracking=pinned
    else
        notes="${notes}ref $ref is not a release tag of the remote"$'\n'
    fi

    case "$tracking" in
        pinned) target=latest-tag; target_sha="$US_TAG_SHA" ;;
        default-branch) target=default-branch; target_sha="$US_HEAD_SHA" ;;
    esac
    if [[ -n "$target_sha" ]]; then
        target_version=$(us_target_version "$target_sha") || target_version=""
        if [[ -z "$target_version" && "$gate" == version ]]; then
            notes="${notes}plugin.json unreadable at the target"$'\n'
        fi
    fi

    if [[ "$tracking" == other ]]; then
        :
    elif [[ -z "$US_GIT" ]]; then
        notes="${notes}remote unreachable"$'\n'
    elif [[ -z "$revision" ]]; then
        notes="${notes}revision not recorded"$'\n'
    else
        if [[ "$revision" =~ ^[0-9a-fA-F]{4,64}$ ]]; then
            rev_full=$(git -C "$US_GIT" rev-parse --verify -q "$revision^{commit}" 2>/dev/null) || rev_full=""
        fi
        if [[ -z "$rev_full" ]]; then
            notes="${notes}revision not found in the remote"$'\n'
        elif [[ "$rev_full" == "$target_sha" ]]; then
            state=current
        elif git -C "$US_GIT" merge-base --is-ancestor "$rev_full" "$target_sha" 2>/dev/null; then
            state=behind
            commits=$(us_commit_list "$rev_full..$target_sha") || commits="[]"
            [[ -n "$commits" ]] || commits="[]"
            count=$(git -C "$US_GIT" rev-list --count "$rev_full..$target_sha" 2>/dev/null) || count=0
            preview=commits
        elif git -C "$US_GIT" merge-base --is-ancestor "$target_sha" "$rev_full" 2>/dev/null; then
            state=ahead
        else
            state=diverged
            notes="${notes}revision and target have diverged"$'\n'
        fi
    fi

    if [[ "$tracking" != default-branch ]]; then
        wu=false
    elif [[ "$harness" == claude && "$user_scope" != true ]]; then
        wu=false
        notes="${notes}scope not updated by this skill"$'\n'
    elif [[ "$state" == behind ]] &&
        { [[ "$gate" == commit ]] || { [[ "$gate" == version && -n "$target_version" && "$version" != "$target_version" ]]; }; }; then
        wu=true
    elif [[ "$gate" == version && -z "$revision" && -n "$target_version" && "$version" != "$target_version" ]]; then
        wu=true
        preview=version-only
    elif [[ "$gate" == version && "$state" == behind && -n "$target_version" ]]; then
        notes="${notes}waits for a version bump"$'\n'
    fi

    if [[ "$wu" == true ]]; then
        cmds=$(us_commands "$harness") || cmds="[]"
    fi
    if [[ "$tracking" == pinned && "$state" == behind ]]; then
        manual="Pinned installs move only by re-pinning: remove the install and add it again at $US_TAG using the README pinned install form (not exercised in the lab)."
    fi

    printf '%s' "$raw" | jq -c --arg caller "$US_HARNESS" --arg tracking "$tracking" --arg target "$target" \
        --arg target_sha "$target_sha" --arg target_version "$target_version" --arg gate "$gate" \
        --arg state "$state" --argjson wu "$wu" --arg preview "$preview" --argjson count "${count:-0}" \
        --argjson commits "$commits" --argjson cmds "$cmds" --arg manual "$manual" --arg notes "$notes" '
        def nn: if . == null or . == "" then null else . end;
        . as $r | {
          harness: $r.harness, method: $r.method, scopes: $r.scopes,
          caller: ($caller != "" and $r.harness == $caller),
          version: ($r.version | nn), revision: ($r.revision | nn),
          tracking: $tracking, ref: ($r.ref | nn), gate: ($gate | nn),
          target: ($target | nn), target_sha: ($target_sha | nn), target_version: ($target_version | nn),
          state: $state, will_update: $wu, preview: $preview,
          commit_count: $count, commits: $commits, update_commands: $cmds,
          manual: ($manual | nn), notes: ($notes | split("\n") | map(select(. != "")))}
        + (if $r.mixed == true then {mixed: true} else {} end)
        + (if $r.skills != null then {skills: $r.skills} else {} end)'
}

us_run_reader() {
    local reader="$1" file="$US_SCRATCH/raw.jsonl" raw fin
    "$reader" > "$file"
    while IFS= read -r raw; do
        [[ -n "$raw" ]] || continue
        if fin=$(printf '%s' "$raw" | us_classify) && [[ -n "$fin" ]]; then
            US_ROWS="${US_ROWS}${fin}"$'\n'
        else
            us_err "internal: classification failed in $reader"
        fi
    done < "$file"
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
    export GIT_TERMINAL_PROMPT=0
    us_remote_init
    us_run_reader us_read_claude
    us_run_reader us_read_duo
    us_emit
}

if [[ -z "${UPDATE_STATUS_LIB:-}" ]]; then
    us_main "$@"
fi
