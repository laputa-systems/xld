#!/bin/sh
# Validates historical unit evidence; field supports historical scope checks.
# Usage: ledger.sh check|status|field UNIT owns|check (REVISION reads that revision)
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
mode=${1:?usage: ledger.sh check|status|field UNIT owns|check}
case "$mode:${3:-}" in check:|status:|field:owns|field:check) ;; *) echo "ledger: only check, status and field are supported" >&2; exit 2 ;; esac
units=conformance/units.tsv
briefs=conformance/briefs.md
if [ -n "${REVISION:-}" ]; then
    mkdir -p .work/tmp
    directory=$(mktemp -d .work/tmp/ledger.XXXXXX)
    trap 'rm -rf "$directory"' EXIT
    trap 'exit 1' HUP INT TERM
    git show "$REVISION:$units" >"$directory/units.tsv"
    git show "$REVISION:$briefs" >"$directory/briefs.md"
    units=$directory/units.tsv
    briefs=$directory/briefs.md
fi
awk -v mode="$mode" -v unit="${2:-}" -v field="${3:-}" -v briefs="$briefs" -f dev/ledger.awk "$units"
