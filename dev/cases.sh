#!/bin/sh
# Runs the named cases with xld on every machine this host can judge and fails unless all of them pass.
# Usage: cases.sh ladder/13-archive donor/whole-archive @pack-gc ...   
# @UNIT means the donor cases packs.tsv gives UNIT. The single argument "recorded" means every recorded pass.
# With RESULTS=FILE the rows of that suite run decide, and nothing runs again.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
[ "$#" -gt 0 ] || { echo "usage: cases.sh CASE..." >&2; exit 2; }
mkdir -p .work/tmp
: >.work/tmp/wanted
if [ "$*" = recorded ]; then
    awk -F '\t' '!/^#/ && NF { print $1 "\t" $2 }' conformance/passing.tsv >.work/tmp/wanted
    set --
fi
for name in "$@"; do
    case "$name" in
        @*) awk -v want="${name#@}" -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv ;;
        *) echo "$name" ;;
    esac
done >.work/tmp/names
[ -s .work/tmp/names ] || [ "$#" -eq 0 ] || { echo "cases: nothing matches $*" >&2; exit 2; }
while read -r id; do
    awk -F '\t' -v id="$id" '$1 == id && $4 != "excluded" { print $1 "\t" $2; found = 1 } END { exit !found }' conformance/cases.tsv >>.work/tmp/wanted ||
        { echo "cases: no such case: $id" >&2; exit 2; }
done <.work/tmp/names
if [ -n "${RESULTS:-}" ]; then
    awk -F '\t' 'FNR == NR { want[$1 FS $2] = 1; next } ($1 FS $2) in want' .work/tmp/wanted "$RESULTS" >.work/cases.tsv
    [ -s .work/cases.tsv ] || { echo "cases: $RESULTS has none of them" >&2; exit 2; }
else
    sh dev/lab.sh sh -c 'sh dev/lab/tools.sh check && exec xsh dev/lab/suite.xsh -- xld .work/cases.tsv --list .work/tmp/wanted --jobs "$1"' sh "${XLD_JOBS:-0}"
fi
status=0
awk -v mode=require -f dev/score.awk conformance/cases.tsv conformance/passing.tsv .work/cases.tsv || status=$?
[ "$status" -eq 0 ] || echo "cases: full logs are in .work/cases.tsv.d/" >&2
exit "$status"
