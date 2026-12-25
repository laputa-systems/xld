#!/bin/sh
# Queries the unit ledger of a revision, or of the working tree. Claims come from origin's hill/ branches.
# Usage: ledger.sh check|status|next|brief UNIT|field UNIT NAME   (REVISION=origin/main reads that revision)
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
mode=${1:?usage: ledger.sh check|status|next|brief UNIT|field UNIT NAME}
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
claims=
case "$mode" in
    check | brief) ;;
    *) claims=$(git for-each-ref --format='%(refname:lstrip=4)' refs/remotes/origin/hill | tr '\n' ' ') ;;
esac
awk -v mode="$mode" -v unit="${2:-}" -v field="${3:-}" -v claims="$claims" -v briefs="$briefs" -f dev/ledger.awk "$units"
