#!/usr/bin/env bash
# Goldstein & Segall, Automatic and Continuous Software Architecture Validation
# (ICSE 2015), https://research.ibm.com/publications/automatic-and-continuous-software-architecture-validation:
# make comparison repeatable in CI against an unchanged approved contract, rather
# than requiring the agent to construct a new graph by hand for every change.
set -euo pipefail
[[ $# == 5 ]] || { echo 'Usage: review-npm-architecture.sh REPO CONTRACT_COMMIT CONTRACT_PATH BASE_COMMIT HEAD_COMMIT' >&2; exit 2; }
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
bash "$here/collect-npm-architecture.sh" "$@" > "$tmp" || exit 2
bash "$here/check-architecture.sh" "$tmp" "$2" "$4" "$5"
