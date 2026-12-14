#!/usr/bin/env bash
# update-status — report installs of the skills pack and what an update would do.
# In library mode (sourced by the test harness) skip set -euo pipefail and do not dispatch.
if [[ -z "${UPDATE_STATUS_LIB:-}" ]]; then set -euo pipefail; fi

US_REPO="scuba10steve/skills"
US_DEFAULT_REMOTE="https://github.com/scuba10steve/skills.git"
US_SEP=$'\037'
US_JQ_NN='def nn: if . == null or . == "" then null else . end;'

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
    local remote="${UPDATE_REMOTE:-$US_DEFAULT_REMOTE}" dir clone_err tag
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
    tag=$(git -C "$dir" tag -l 2>/dev/null | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -t. -k1.2,1n -k2,2n -k3,3n | tail -n 1) || tag=""
    if [[ -n "$tag" ]]; then
        US_TAG="$tag"
        US_TAG_SHA=$(git -C "$dir" rev-parse --verify -q "$tag^{commit}" 2>/dev/null) || US_TAG_SHA=""
    fi
    return 0
}

us_remote_json() {
    local status=ok
    [[ -n "$US_GIT" ]] || status=unreachable
    jq -nc --arg status "$status" --arg tag "$US_TAG" --arg tag_sha "$US_TAG_SHA" \
        --arg branch "$US_BRANCH" --arg sha "$US_HEAD_SHA" "$US_JQ_NN"'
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
    local harness="$1" names="${2:-}" discover="${3:-}" source="${4:-}" cmd="" re='^[A-Za-z0-9._~:/@+][A-Za-z0-9._~:/@+-]*$'
    case "$harness" in
        claude) set -- "claude plugin marketplace update scuba10steve" "claude plugin update skills@scuba10steve --scope user" ;;
        duo) set -- "duo plugin marketplace update scuba10steve" "duo plugin update skills@scuba10steve" ;;
        codex) set -- "codex plugin marketplace upgrade scuba10steve" ;;
        gemini) set -- "echo y | gemini extensions update skills" ;;
        skills)
            if [[ -n "$names" ]]; then
                cmd="npx skills update -g -y $names"
                [[ "$discover" == --discover ]] && cmd="$cmd --discover"
                set -- "$cmd"
            elif [[ "$discover" == --discover && "$source" =~ $re ]]; then
                set -- "npx skills update -g -y --discover --source $source"
            else
                set --
            fi ;;
        *) set -- ;;
    esac
    if (( $# )); then
        printf '%s\n' "$@" | jq -Rnc '[inputs]'
    else
        echo '[]'
    fi
}

US_PLUGIN_KEY="skills@scuba10steve"
US_MSRC="null"
US_JQ_SOURCE='
    def mref: ($m | if type == "object" then (.ref // null) else null end);
    def msource: ($m | if type == "object" then (.url // .repo // .path // null)
                       elif type == "string" then . else null end);
'

us_read_marketplace_source() {
    local mk="$1"
    US_MSRC="null"
    [[ -f "$mk" ]] || return 0
    if jq -e . "$mk" >/dev/null 2>&1; then
        US_MSRC=$(jq -c '.scuba10steve.source // null' "$mk" 2>/dev/null) || US_MSRC="null"
        [[ -n "$US_MSRC" ]] || US_MSRC="null"
    else
        us_err "cannot parse $mk"
    fi
    return 0
}

us_load_installs() {
    local plug="$1" mk="$2"
    [[ -f "$plug" ]] || return 1
    if ! jq -e . "$plug" >/dev/null 2>&1; then
        us_err "cannot parse $plug"
        return 1
    fi
    if ! jq -e --arg k "$US_PLUGIN_KEY" '
        (.plugins | type) == "object" and
        (.plugins[$k] as $e | $e == null or
          (($e | type) == "array" and all($e[]; (.scope | type) == "string" and (.version | type) == "string")))' \
        "$plug" >/dev/null 2>&1; then
        us_err "unexpected shape in $plug"
        return 1
    fi
    us_read_marketplace_source "$mk"
    return 0
}

us_read_plugin() {
    local plug="$1" mk="$2" rows
    us_load_installs "$plug" "$mk" || return 0
    rows=$(jq -c --arg k "$US_PLUGIN_KEY" --argjson m "$US_MSRC" "$US_JQ_SOURCE$3" "$plug" 2>/dev/null) || {
        us_err "cannot read installs from $plug"
        return 0
    }
    [[ -z "$rows" ]] || printf '%s\n' "$rows"
}

us_read_claude() {
    us_read_plugin "$HOME/.claude/plugins/installed_plugins.json" "$HOME/.claude/plugins/known_marketplaces.json" '
        (.plugins[$k] // [])[] |
        {harness: "claude", method: "plugin", scopes: [.scope], version: .version,
         revision: (.gitCommitSha // null), ref: mref, source: msource,
         has_source: ($m != null), mixed: false}'
}

us_read_duo() {
    us_read_plugin "$HOME/.gitlab/duo/installed_plugins.json" "$HOME/.gitlab/duo/known_marketplaces.json" '
        (.plugins[$k] // []) as $e |
        if ($e | length) == 0 then empty else
          ($e | sort_by(.version | split(".") | map(tonumber? // 0)) | .[0]) as $lo |
          {harness: "duo", method: "plugin", scopes: [$e[].scope], version: $lo.version,
           revision: ($lo.installedRevision // null), ref: mref, source: msource,
           has_source: ($m != null),
           mixed: ((($e | map(.version) | unique | length) > 1) or (($e | map(.installedRevision) | unique | length) > 1))}
        end'
}

us_checkout_head() {
    [[ -e "$1/.git" ]] || return 0
    GIT_OPTIONAL_LOCKS=0 git -C "$1" rev-parse HEAD 2>/dev/null || true
}

us_toml_marketplace() {
    awk '
        /^\[/ { intable = ($0 ~ /^\[marketplaces\."?scuba10steve"?\][ \t]*(#.*)?$/); if (intable) print "T"; next }
        intable {
            line = $0
            for (k = 1; k <= 2; k++) {
                key = (k == 1) ? "source" : "ref"
                if (line ~ "^[ \t]*" key "[ \t]*=") {
                    v = line
                    sub(/^[^=]*=[ \t]*/, "", v)
                    sub(/^"/, "", v)
                    sub(/".*$/, "", v)
                    print ((k == 1) ? "S" : "R") v
                }
            }
        }' "$1"
}

us_read_codex() {
    local base="$HOME/.codex/plugins/cache/scuba10steve/skills" cfg="$HOME/.codex/config.toml"
    local dir name version revision="" line has_source=false source="" ref=""
    local names=""
    for dir in "$base"/*/; do
        [[ -d "$dir" ]] || continue
        name=$(basename "$dir")
        names="${names}${name}"$'\n'
    done
    [[ -n "$names" ]] || return 0
    version=$(printf '%s' "$names" | jq -Rnr '[inputs | select(. != "")] | sort_by(split(".") | map(tonumber? // 0)) | last')
    revision=$(us_checkout_head "$base/$version")
    if [[ -f "$cfg" ]]; then
        while IFS= read -r line; do
            case "$line" in
                T) has_source=true ;;
                S*) source="${line#S}" ;;
                R*) ref="${line#R}" ;;
            esac
        done < <(us_toml_marketplace "$cfg")
    fi
    jq -nc --arg v "$version" --arg rev "$revision" --arg ref "$ref" --arg src "$source" --argjson hs "$has_source" "$US_JQ_NN"'
        {harness: "codex", method: "plugin", scopes: ["user"], version: $v, revision: ($rev | nn),
         ref: ($ref | nn), source: ($src | nn), has_source: $hs, mixed: false}'
}

us_read_gemini() {
    local dir="$HOME/.gemini/extensions/skills" rec version revision
    rec="$dir/.gemini-extension-install.json"
    [[ -f "$rec" ]] || return 0
    if ! jq -e 'type == "object"' "$rec" >/dev/null 2>&1; then
        us_err "cannot parse $rec"
        return 0
    fi
    revision=$(us_checkout_head "$dir")
    version=$(jq -r '(.version // empty) | strings' "$dir/gemini-extension.json" 2>/dev/null) || version=""
    jq -c --arg v "$version" --arg rev "$revision" "$US_JQ_NN"'
        {harness: "gemini", method: "extension", scopes: ["user"], version: ($v | nn),
         revision: ($rev | nn), ref: ((.ref // null) | if type == "string" then nn else null end),
         source: ((.source // null) | if type == "string" then nn else null end),
         has_source: ((.source | type) == "string"), mixed: false}' "$rec"
}

us_target_version() {
    git -C "$US_GIT" show "$1:plugin.json" 2>/dev/null | jq -r '(.version // empty) | strings' 2>/dev/null
}

us_commit_list() {
    git -C "$US_GIT" log --format='%H%x1f%s' "$@" 2>/dev/null |
        jq -Rnc '[inputs | select(length > 0) | split("\u001f") | {sha: .[0][0:7], subject: (.[1:] | join("\u001f"))}] | .[:50]'
}

us_resolve() {
    [[ "$1" =~ ^[0-9a-fA-F]{4,64}$ ]] || return 0
    git -C "$US_GIT" rev-parse --verify -q "$1^{commit}" 2>/dev/null || true
}

us_folder_group() {
    local lock="$1" idx="$2" all_idx="$3" src="$4" gcount="$5" primary="$6" cs c d revision="" full ok all_ok=1 mixed=false
    local -a fulls=()
    cs=$(jq -r --argjson idx "[$idx]" '(.skills // {} | to_entries) as $a |
        [$idx[] as $i | $a[$i].value.commit | if type == "string" then . else "" end] | unique | .[]' "$lock" 2>/dev/null) || cs=""
    [[ "$(printf '%s\n' "$cs" | grep -c .)" -gt 1 ]] && mixed=true
    if [[ -n "$US_GIT" ]]; then
        while IFS= read -r c; do
            full=$(us_resolve "$c")
            if [[ -n "$full" ]]; then fulls+=("$full"); else all_ok=0; fi
        done <<< "$cs"
        if (( all_ok )) && (( ${#fulls[@]} )); then
            for c in "${fulls[@]}"; do
                ok=1
                for d in "${fulls[@]}"; do
                    git -C "$US_GIT" merge-base --is-ancestor "$c" "$d" 2>/dev/null || { ok=0; break; }
                done
                if (( ok )); then revision="$c"; break; fi
            done
        fi
    elif [[ "$mixed" == false && "$cs" =~ ^[0-9a-fA-F]{4,64}$ ]]; then
        revision="$cs"
    fi
    jq -c --argjson idx "[$idx]" --argjson all "[$all_idx]" --arg src "$src" --arg rev "$revision" --argjson mixed "$mixed" \
        --argjson gcount "$gcount" --argjson primary "$primary" '
        (.skills // {} | to_entries) as $a | [$idx[] as $i | $a[$i]] as $p |
        {harness: "skills", method: "folder", scopes: ["user"], version: null,
         revision: ($rev | if . == "" then null else . end),
         ref: ($p[0].value.ref | if type == "string" and . != "" then . else null end),
         source: $src, has_source: true, mixed: $mixed,
         folder_rows: $gcount, primary: $primary,
         lock_source: ([$all[] as $i | $a[$i].value.source | strings] | unique | if length == 1 then .[0] else "" end),
         all_names: [$all[] as $i | $a[$i].key],
         skills: ($p | map({name: .key,
                            commit: (.value.commit | if type == "string" then . else "" end),
                            folder: ((.value.skillPath | if type == "string" and endswith("/SKILL.md") then .[:-9] else null end)
                                     // ("skills/" + .key))}))}' "$lock" 2>/dev/null ||
        us_err "cannot read installs from $lock"
    return 0
}

us_read_folder() {
    local lock="$HOME/.agents/.skill-lock.json" idx="" i=0 s u pick="" pick_s="" g gcount first=true
    local groups
    [[ -f "$lock" ]] || return 0
    if ! jq -e . "$lock" >/dev/null 2>&1; then
        us_err "cannot parse $lock"
        return 0
    fi
    if ! jq -e '(.skills | type) == "object" or .skills == null' "$lock" >/dev/null 2>&1; then
        us_err "unexpected shape in $lock"
        return 0
    fi
    while IFS="$US_SEP" read -r s u; do
        if us_source_is_pack "$u"; then
            [[ -n "$pick" ]] || pick="$u"
            idx="${idx:+$idx,}$i"
        elif us_source_is_pack "$s"; then
            [[ -n "$pick_s" ]] || pick_s="$s"
            idx="${idx:+$idx,}$i"
        fi
        i=$((i + 1))
    done < <(jq -r '(.skills // {}) | to_entries[] |
        [(.value | if type == "object" then ((.source | strings) // "") else "" end),
         (.value | if type == "object" then ((.sourceUrl | strings) // "") else "" end)] |
        map(gsub("[\r\n\u001f]"; " ")) | join("\u001f")' "$lock" 2>/dev/null)
    [[ -n "$idx" ]] || return 0
    [[ -n "$pick" ]] || pick="$pick_s"
    groups=$(jq -r --argjson idx "[$idx]" '(.skills // {} | to_entries) as $a |
        [$idx[] as $i | {i: $i, r: ($a[$i].value.ref | if type == "string" then . else "" end)}] |
        group_by(.r) | .[] | map(.i | tostring) | join(",")' "$lock" 2>/dev/null) || groups="$idx"
    gcount=$(printf '%s\n' "$groups" | grep -c .) || gcount=1
    while IFS= read -r g; do
        [[ -n "$g" ]] || continue
        us_folder_group "$lock" "$g" "$idx" "$pick" "$gcount" "$first"
        first=false
    done <<< "$groups"
    return 0
}

us_new_skills() {
    local sha="$1" have="$2" n
    git -C "$US_GIT" -c core.quotepath=false ls-tree -z -d --name-only "$sha:skills/" 2>/dev/null |
        { while IFS= read -r -d '' n; do printf '%s\n' "${n//$'\n'/ }"; done; } |
        jq -Rnc --argjson have "$have" '[inputs | select(length > 0) | select(. as $n | $have | index([$n]) | not)] | sort | unique'
}

us_folder_state() {
    local i=0 commit folder full rc bad="" pend="" shas="$US_SCRATCH/folder-shas" ordered="$US_SCRATCH/folder-ordered" badnames
    : > "$shas"
    while IFS="$US_SEP" read -r -d '' commit folder; do
        full=$(us_resolve "$commit")
        if [[ -z "$full" ]] ||
            { [[ "$full" != "$target_sha" ]] && ! git -C "$US_GIT" merge-base --is-ancestor "$full" "$target_sha" 2>/dev/null; }; then
            bad="${bad:+$bad,}$i"
        else
            rc=0
            git --literal-pathspecs -c core.quotepath=false -C "$US_GIT" diff --quiet "$full" "$target_sha" -- "$folder" 2>/dev/null || rc=$?
            if (( rc == 1 )); then
                pend="${pend:+$pend,}$i"
                git --literal-pathspecs -C "$US_GIT" log --format=%H "$full..$target_sha" -- "$folder" >> "$shas" 2>/dev/null || true
            elif (( rc > 1 )); then
                bad="${bad:+$bad,}$i"
            fi
        fi
        i=$((i + 1))
    done < <(printf '%s' "$raw" | jq -j '.skills[] | [.commit, .folder] | join("\u001f") + "\u0000"')
    if [[ -n "$bad" ]]; then
        state=unknown
        badnames=$(printf '%s' "$raw" | jq -r --argjson b "[$bad]" '[$b[] as $i | .skills[$i].name | gsub("[\r\n]"; " ")] | join(", ")')
        notes="${notes}skill commit missing from the remote or not an ancestor of the target: ${badnames}"$'\n'
        return 0
    fi
    pend_idx="$pend"
    if [[ -z "$pend" ]]; then
        state=current
        return 0
    fi
    state=behind
    preview=commits
    sort -u "$shas" -o "$shas"
    git -C "$US_GIT" rev-list --reverse --topo-order "$target_sha" 2>/dev/null | grep -Fxf "$shas" > "$ordered" || true
    count=$(grep -c . "$ordered") || count=0
    commits=$(us_commit_list --no-walk=unsorted --stdin < "$ordered") || commits="[]"
    [[ -n "$commits" ]] || commits="[]"
    return 0
}

us_repin_text() {
    local harness="$1" source="$2" tag="$3" names="${4:-}" cmds=""
    if printf '%s' "$source" | jq -Rse 'test("\\A[A-Za-z0-9._~:/@+][A-Za-z0-9._~:/@+-]*\\z")' >/dev/null 2>&1 &&
        [[ "$source" == *://* || "$source" == /* || "$source" == git@* ]]; then
        case "$harness" in
            claude|duo)
                cmds="$harness plugin uninstall $US_PLUGIN_KEY && $harness plugin marketplace remove scuba10steve && $harness plugin marketplace add $source#$tag && $harness plugin install $US_PLUGIN_KEY" ;;
            codex)
                cmds="codex plugin remove $US_PLUGIN_KEY && codex plugin marketplace remove scuba10steve && codex plugin marketplace add $source --ref $tag && codex plugin add $US_PLUGIN_KEY" ;;
            gemini)
                cmds="gemini extensions uninstall skills && gemini extensions install $source --ref $tag" ;;
            skills)
                cmds="npx skills add $source#$tag -g -a <agent…>${names:+ -s $names}" ;;
        esac
    fi
    if [[ -n "$cmds" ]]; then
        printf 'To move to %s, run: %s If a step fails, re-run the install form from https://github.com/scuba10steve/skills#install.' "$tag" "$cmds"
    else
        printf 'To move to %s, remove this install and add it again at that tag (see https://github.com/scuba10steve/skills#install).' "$tag"
    fi
}

# reads: stdin; sets: raw harness method version revision ref source has_source user_scope primary folder_rows lock_source
us_row_read() {
    raw=$(cat)
    IFS="$US_SEP" read -r -d '' harness method version revision ref source has_source user_scope primary folder_rows lock_source < <(
        printf '%s' "$raw" | jq -j '
            [(.harness, .method, .version, .revision, .ref, .source | . // "" | tostring),
             (.has_source, (.scopes == ["user"]), (.primary // false) | tostring),
             ((.folder_rows // 0), (.lock_source // "") | tostring)]
            | map(gsub("\u001f"; " ")) | join("\u001f")') || true
}

# reads: harness method; sets: gate
us_row_gate() {
    case "$method" in
        folder) gate=folder ;;
        *) case "$harness" in
               claude|duo) gate=version ;;
               codex|gemini) gate=commit ;;
           esac ;;
    esac
}

# reads: has_source source ref; sets: tracking notes
us_row_tracking() {
    if [[ "$has_source" != "true" ]]; then
        notes="${notes}no marketplace record"$'\n'
    elif ! us_source_is_pack "$source"; then
        notes="${notes}source ${source:-unknown} is not the pack's remote"$'\n'
    elif [[ -z "$ref" ]]; then
        tracking=default-branch
    elif [[ -z "$US_GIT" ]]; then
        notes="${notes}remote unreachable; ref $ref not checked"$'\n'
    elif [[ "$ref" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] &&
        git -C "$US_GIT" rev-parse --verify -q "refs/tags/$ref^{commit}" >/dev/null 2>&1; then
        tracking=pinned
    else
        notes="${notes}ref $ref is not a release tag of the remote"$'\n'
    fi
}

# reads: tracking gate; sets: target target_sha target_version notes
us_row_target() {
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
}

# reads: revision target_sha; sets: state commits count preview notes
us_plugin_state() {
    local rev_full
    if [[ -z "$revision" ]]; then
        notes="${notes}revision not recorded"$'\n'
        return 0
    fi
    rev_full=$(us_resolve "$revision")
    if [[ -z "$rev_full" ]]; then
        notes="${notes}revision not found in the remote"$'\n'
    elif [[ "$rev_full" == "$target_sha" ]]; then
        state=current
    elif git -C "$US_GIT" merge-base --is-ancestor "$rev_full" "$target_sha" 2>/dev/null; then
        state=behind
        commits=$(us_commit_list --reverse "$rev_full..$target_sha" --) || commits="[]"
        [[ -n "$commits" ]] || commits="[]"
        count=$(git -C "$US_GIT" rev-list --count "$rev_full..$target_sha" 2>/dev/null) || count=0
        preview=commits
    elif git -C "$US_GIT" merge-base --is-ancestor "$target_sha" "$rev_full" 2>/dev/null; then
        state=ahead
    else
        state=diverged
        notes="${notes}revision and target have diverged"$'\n'
    fi
}

# reads: tracking method; sets: state commits count preview pend_idx notes
us_row_state() {
    if [[ "$tracking" == other ]]; then
        return 0
    elif [[ -z "$US_GIT" ]]; then
        notes="${notes}remote unreachable"$'\n'
    elif [[ "$method" == folder ]]; then
        us_folder_state
    else
        us_plugin_state
    fi
}

# folder rows only; reads: raw primary target_sha pend_idx; sets: lock_source new_skills preview skills_json bad_names
us_folder_extras() {
    us_source_is_pack "$lock_source" || lock_source=""
    if [[ "$primary" == true && -n "$US_GIT" && -n "$target_sha" ]]; then
        new_skills=$(us_new_skills "$target_sha" "$(printf '%s' "$raw" | jq -c '.all_names')") || new_skills="[]"
        [[ -n "$new_skills" ]] || new_skills="[]"
    fi
    if [[ "$new_skills" != "[]" && "$preview" == none ]]; then
        preview=new-skills
    fi
    skills_json=$(printf '%s' "$raw" | jq -c --argjson p "[$pend_idx]" '
        .skills | to_entries | map(.key as $i | .value | {name, commit, pending: ($p | index($i) != null)})') || skills_json="null"
    bad_names=$(printf '%s' "$raw" | jq -r '[.skills[].name | select(test("\\A[A-Za-z0-9_][A-Za-z0-9._-]*\\z") | not) | gsub("[\r\n]"; " ")] | join(", ")')
}

# reads: gate target_version version
us_row_gate_met() {
    case "$gate" in
        commit|folder) return 0 ;;
        version) [[ -n "$target_version" && "$version" != "$target_version" ]] ;;
        *) return 1 ;;
    esac
}

# the spec's will_update rules, first match decides; reads: tracking harness user_scope state gate revision version target_version new_skills bad_names; sets: wu preview notes
us_row_decide() {
    wu=false
    if [[ -n "$bad_names" ]]; then
        notes="${notes}skill name not safe in a command: ${bad_names}"$'\n'
    elif [[ "$tracking" != default-branch ]]; then
        :
    elif [[ "$harness" == claude && "$user_scope" != true ]]; then
        notes="${notes}scope not updated by this skill"$'\n'
    elif [[ "$state" == behind ]] && us_row_gate_met; then
        wu=true
    elif [[ "$gate" == folder && "$state" == current && "$new_skills" != "[]" ]]; then
        wu=true
    elif [[ "$gate" == version && -z "$revision" && -n "$target_version" && "$version" != "$target_version" ]]; then
        wu=true
        preview=version-only
    elif [[ "$gate" == version && "$state" == behind && -n "$target_version" ]]; then
        notes="${notes}waits for a version bump"$'\n'
    fi
    return 0
}

# folder rows only; reads: harness skills_json new_skills pend_idx folder_rows lock_source; sets: cmds notes
us_folder_commands() {
    local names discover=""
    names=$(printf '%s' "$skills_json" | jq -r '[.[] | select(.pending) | .name] | sort | join(" ")') || names=""
    [[ "$new_skills" == "[]" ]] || discover="--discover"
    if [[ -n "$names" ]]; then
        cmds=$(us_commands "$harness" "$names" "$discover") || cmds="[]"
    elif [[ -n "$discover" && -z "$pend_idx" ]]; then
        if [[ "$folder_rows" == 1 ]]; then
            cmds=$(us_commands "$harness" "" "$discover" "$lock_source") || cmds="[]"
        fi
        if [[ "$cmds" == "[]" ]]; then
            notes="${notes}new skills available; add them with npx skills add (see https://github.com/scuba10steve/skills#install)"$'\n'
        fi
    else
        notes="${notes}no pending skill names could be read"$'\n'
    fi
}

# reads: wu method harness; sets: cmds notes, and wu (the only place a decided true is turned back to false)
us_row_commands() {
    if [[ "$wu" != true ]]; then
        return 0
    fi
    if [[ "$method" == folder ]]; then
        us_folder_commands
    else
        cmds=$(us_commands "$harness") || cmds="[]"
    fi
    if [[ "$cmds" == "[]" ]]; then
        wu=false
    fi
}

# reads: tracking state new_skills revision target_version version method folder_rows bad_names raw harness source; sets: manual
us_row_manual() {
    local repin_source repin_names=""
    if [[ "$tracking" == pinned ]] &&
        { [[ "$state" == behind ]] || [[ "$new_skills" != "[]" ]] || { [[ -z "$revision" && -n "$target_version" && "$version" != "$target_version" ]]; }; }; then
        repin_source="$source"
        if [[ "$method" == folder && "$folder_rows" -gt 1 ]]; then
            if [[ -n "$bad_names" ]]; then
                repin_source=""
            else
                repin_names=$(printf '%s' "$raw" | jq -r '[.skills[].name] | sort | join(" ")')
            fi
        fi
        manual=$(us_repin_text "$harness" "$repin_source" "$US_TAG" "$repin_names")
    fi
}

# reads: every row variable
us_row_emit() {
    printf '%s' "$raw" | jq -c --arg caller "$US_HARNESS" --arg tracking "$tracking" --arg target "$target" \
        --arg target_sha "$target_sha" --arg target_version "$target_version" --arg gate "$gate" \
        --arg state "$state" --argjson wu "$wu" --arg preview "$preview" --argjson count "${count:-0}" \
        --argjson skills "$skills_json" --argjson new_skills "$new_skills" --slurpfile commits <(printf '%s' "$commits") --argjson cmds "$cmds" --arg manual "$manual" --arg notes "$notes" "$US_JQ_NN"'
        . as $r | {
          harness: $r.harness, method: $r.method, scopes: $r.scopes,
          caller: ($caller != "" and ($r.harness == $caller or ($caller == "opencode" and $r.harness == "skills"))),
          version: ($r.version | nn), revision: ($r.revision | nn),
          tracking: $tracking, ref: ($r.ref | nn), gate: ($gate | nn),
          target: ($target | nn), target_sha: ($target_sha | nn), target_version: ($target_version | nn),
          state: $state, will_update: $wu, preview: $preview,
          commit_count: $count, commits: $commits[0], update_commands: $cmds,
          manual: ($manual | nn), notes: ($notes | split("\n") | map(select(. != "")))}
        + {mixed: ($r.mixed == true)}
        + (if $skills != null then {skills: $skills, new_skills: $new_skills} else {} end)'
}

us_classify() {
    local raw
    local harness method version revision ref source has_source user_scope primary folder_rows lock_source
    local gate="" tracking="other"
    local target="" target_sha="" target_version=""
    local state="unknown" commits="[]" count=0 pend_idx=""
    local skills_json="null" new_skills="[]" bad_names=""
    local wu="false" preview="none" cmds="[]" manual="" notes=""
    us_row_read
    us_row_gate
    us_row_tracking
    us_row_target
    us_row_state
    if [[ "$method" == folder ]]; then
        us_folder_extras
    fi
    us_row_decide
    us_row_commands
    us_row_manual
    us_row_emit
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
        printf '{"repo":"%s","remote":null,"installs":[],"not_inspected":[],"errors":[{"text":"internal: document assembly failed"}]}\n' "$US_REPO"
    fi
}

us_main() {
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
    while (( $# )); do
        case "$1" in
            --harness)
                [[ $# -ge 2 ]] || { echo "--harness needs a value" >&2; return 1; }
                case "$2" in
                    claude|codex|gemini|duo|kiro|cursor|opencode) ;;
                    *) echo "Unknown harness: $2" >&2; return 1 ;;
                esac
                US_HARNESS="$2"; shift 2 ;;
            -h|--help) us_usage; return 0 ;;
            *) echo "Unknown flag: $1" >&2; us_usage >&2; return 1 ;;
        esac
    done
    command -v jq >/dev/null 2>&1 || { echo "jq is required" >&2; return 2; }
    command -v git >/dev/null 2>&1 || { echo "git is required" >&2; return 2; }
    US_SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/update-status.XXXXXX") || { echo "cannot create scratch directory" >&2; return 1; }
    trap us_cleanup EXIT
    export GIT_TERMINAL_PROMPT=0
    us_remote_init
    us_run_reader us_read_claude
    us_run_reader us_read_duo
    us_run_reader us_read_codex
    us_run_reader us_read_gemini
    us_run_reader us_read_folder
    us_emit
}

if [[ -z "${UPDATE_STATUS_LIB:-}" ]]; then
    us_main "$@"
fi
