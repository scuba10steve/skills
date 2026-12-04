#!/usr/bin/env bash
# forge-stub — stands in for gh and glab (symlinked under both names) in pr-context tests.
# Needs ARGV_LOG and FIX; KNOWN_GH and KNOWN_GL name the hosts that count as logged in.
cli=${0##*/}
echo "$cli $* DBG=${GLAB_DEBUG_HTTP:-unset}/${GH_DEBUG:-unset}/${DEBUG:-unset}" >> "$ARGV_LOG"
FX="$FIX"
fx() { if [[ -f "$FX/$1" ]]; then printf '%s' "$FX/$1"; else printf '%s' "$FIX/$1"; fi; }
if [[ "$cli" == glab && "$1" == api && "$2" == -R && "$4" == projects/* ]]; then
    seg=${4#projects/}; seg=${seg%%/*}; seg=${seg%%\?*}
    [[ -d "$FIX/$seg" ]] && FX="$FIX/$seg"
fi
if [[ "$1 $2 $3" == "auth status --hostname" ]]; then
    case "$cli" in gh) known=${KNOWN_GH:-} ;; *) known=${KNOWN_GL:-} ;; esac
    if [[ -n "$known" && "$4" == "$known" ]]; then exit 0; fi
    echo "not logged in" >&2
    exit 1
fi
if [[ "$cli" == gh && "$1" == api && "$2" == --hostname && "$4" == user ]]; then
    [[ -f "$FIX/fail-me" ]] && { echo boom >&2; exit 1; }
    if [[ "$*" == *"--jq .login"* ]]; then jq -r .login "$FIX/gh-user.json"; else cat "$FIX/gh-user.json"; fi
    exit 0
fi
if [[ "$cli" == glab && "$1" == api && "$2" == -R && "$4" == user ]]; then
    [[ -f "$FIX/fail-me" ]] && { echo boom >&2; exit 1; }
    cat "$FIX/glab-user.json"
    exit 0
fi
if [[ "$cli" == glab && "$1" == api && "$2" == -R && "$4" == projects/*/repository/tree\?* ]]; then
    [[ -f "$FIX/fail-tree" ]] && { echo "HTTP 500 Internal Server Error" >&2; exit 1; }
    if [[ -f "$(fx "glab-tree.json")" ]]; then cat "$(fx "glab-tree.json")"; exit 0; fi
    echo "404 Not Found" >&2
    exit 1
fi
if [[ "$cli" == glab && "$1" == api && "$2" == -R && "$4" == projects/*/repository/files/* ]]; then
    fpath=${4#*/files/}; fpath=${fpath%%\?*}; fpath=${fpath//%2F//}
    [[ -f "$FIX/fail-file" ]] && { echo "HTTP 500 Internal Server Error" >&2; exit 1; }
    if [[ -f "$(fx "glab-file-${fpath//\//_}.json")" ]]; then cat "$(fx "glab-file-${fpath//\//_}.json")"; exit 0; fi
    if [[ -f "$(fx "glab-file-${fpath##*/}.json")" ]]; then cat "$(fx "glab-file-${fpath##*/}.json")"; exit 0; fi
    echo "404 Not Found" >&2
    exit 1
fi
if [[ "$cli" == glab && "$1" == api && "$2" == -R && "$4" == groups/*/members/all* ]]; then
    [[ -f "$FIX/fail-group" ]] && { echo "HTTP 500 Internal Server Error" >&2; exit 1; }
    cat "$FIX/glab-group-p${4##*page=}.json"
    exit 0
fi
if [[ "$cli" == glab && "$1" == api && "$2" == -R && "$4" == projects/*/members/all* ]]; then
    [[ -f "$FIX/fail-members" ]] && { echo "HTTP 500 Internal Server Error" >&2; exit 1; }
    cat "$(fx "glab-members-p${4##*page=}.json")"
    exit 0
fi
if [[ "$cli" == gh && "$1" == api && "$2" == --hostname && "$4" == repos/*/collaborators/* ]]; then
    [[ -f "$FIX/fail-collab" ]] && { echo "x509: OSStatus -26276" >&2; exit 1; }
    if grep -qix "${4##*/}" "$FIX/gh-collaborators.txt" 2>/dev/null; then exit 0; fi
    echo "HTTP 404: Not Found" >&2
    exit 1
fi
if [[ "$cli" == glab && "$1" == api && "$2" == -R && "$4" == projects/*/merge_requests\?* ]]; then
    [[ -f "$FIX/fail-history" ]] && { echo "HTTP 500" >&2; exit 1; }
    cat "$(fx "glab-mrs.json")"
    exit 0
fi
if [[ "$cli" == gh && "$1" == pr && "$2" == list && "$3" == -R ]]; then
    [[ -f "$FIX/fail-history" ]] && { echo "HTTP 500" >&2; exit 1; }
    cat "$FIX/gh-pr-list.json"
    exit 0
fi
if [[ "$cli" == glab && "$1" == api && "$2" == -R && "$4" == projects/* ]]; then
    [[ -f "$FIX/fail-project" ]] && { echo "404 Not Found" >&2; exit 1; }
    cat "$(fx "glab-project.json")"
    exit 0
fi
if [[ "$cli" == gh && "$1" == api && "$2" == --hostname && "$4" == repos/* ]]; then
    [[ -f "$FIX/fail-project" ]] && { echo "404 Not Found" >&2; exit 1; }
    jq -r .clone_url "$FIX/gh-project.json"
    exit 0
fi
if [[ "$cli" == gh && "$1 $2" == "pr view" && "$4" == -R ]]; then
    [[ -f "$FIX/fail-verify" ]] && { echo "HTTP 500" >&2; exit 1; }
    cat "$FIX/gh-pr-view.json"
    exit 0
fi
if [[ "$cli" == glab && "$1 $2" == "mr view" && "$4" == -R ]]; then
    [[ -f "$FIX/fail-verify" ]] && { echo "HTTP 500" >&2; exit 1; }
    cat "$FIX/glab-mr-view.json"
    exit 0
fi
echo '[]'
