#!/bin/sh
# Evaluation lane for native compilation coverage of the unchanged xld linker: profile-weighted coverage
# is the share of exclusive CPU time (from `xsht profile --json` on the runtime fixture) spent in
# functions the XSH native translator compiles, and the unlock order ranks translator admission gaps by
# the exclusive time they would unlock. Runs outside the correctness gates and never edits the ledgers.
# Usage: sh dev/native-coverage.sh pins
#        sh dev/native-coverage.sh measure PROFILE.json COMPILED.txt INTERPRETED.txt [OUT.tsv]
#        sh dev/native-coverage.sh record PROFILE.json COMPILED.txt INTERPRETED.txt XLD_REVISION PIN_REVISION TRANSLATOR_REVISION
# measure needs `.work/tools/xsh` for the script and the three inputs: an `xsht profile --json` report of
# `xsh src/main.xsh` on the runtime fixture, the compiled names from `native-lex package` (`grep -o 'name:
# "..."' compiled.rs | sed 's|.*/||'`), and its `interpreted:` lines.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
RECORD=evaluation/native/coverage.tsv
SCRIPT=evaluation/native/coverage.xsh

pins() {
    awk -F '\t' '
        /^# native-coverage/ { head++; next }
        $1 == "summary" { for (i = 2; i <= NF; i++) { split($i, kv, "="); s[kv[1]] = kv[2] } rows++ }
        $1 == "hotspot" { hot++; if (hot == 1 && $5 == "Y") bad = 1 }
        $1 == "unlock" { unl++ }
        END {
            if (head != 1) { print "native-coverage: missing # native-coverage header" > "/dev/stderr"; exit 2 }
            if (rows != 1) { print "native-coverage: need one summary row" > "/dev/stderr"; exit 2 }
            if (s["compiled"] == "" || s["weighted_exclusive_percent_x100"] == "") { print "native-coverage: incomplete summary" > "/dev/stderr"; exit 2 }
            if (unl < 1) { print "native-coverage: no unlock rows" > "/dev/stderr"; exit 2 }
            printf "native-coverage: compiled %s of %d functions, profile-weighted %d.%02d%% of exclusive time\n", s["compiled"], s["compiled"] + s["interpreted"], s["weighted_exclusive_percent_x100"] / 100, s["weighted_exclusive_percent_x100"] % 100
        }' "$RECORD"
}

measure() {
    [ "$#" -ge 3 ] || { echo "native-coverage: usage: measure PROFILE COMPILED INTERPRETED [OUT]" >&2; exit 2; }
    profile=$1; compiled=$2; interpreted=$3; out=${4:-.work/tmp/native-coverage.tsv}
    for f in "$profile" "$compiled" "$interpreted"; do
        [ -s "$f" ] || { echo "native-coverage: missing input: $f" >&2; exit 2; }
    done
    .work/tools/xsh "$SCRIPT" -- "$profile" "$compiled" "$interpreted" "$out"
}

record() {
    [ "$#" -eq 6 ] || { echo "native-coverage: usage: record PROFILE COMPILED INTERPRETED XLD_REVISION PIN_REVISION TRANSLATOR_REVISION" >&2; exit 2; }
    tmp=.work/tmp/native-coverage-record.tsv
    measure "$1" "$2" "$3" "$tmp"
    {
        printf '# native-coverage\tx86_64\txld=%s\tpin=%s\ttranslator=%s\tworkload=runtime-fixture(1217 objects,35.1 MB)\tprofile=xsht profile --json of xsh src/main.xsh\n' "$4" "$5" "$6"
        cat "$tmp"
    } > "$RECORD"
    pins
}

case "${1:-}" in
    pins) pins ;;
    measure) shift; measure "$@" ;;
    record) shift; record "$@" ;;
    *) echo "usage: native-coverage.sh pins|measure|record ..." >&2; exit 2 ;;
esac
