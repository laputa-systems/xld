#!/bin/sh
# Verifies the committed admission manifest against the pinned donor and the pinned tool digests; fails closed.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
fail() { echo "check: $*" >&2; exit 1; }

sh dev/setup.sh >/dev/null
sh dev/manifest.sh > .work/tmp/cases.regenerated
cmp -s .work/tmp/cases.regenerated conformance/cases.tsv || fail "conformance/cases.tsv differs from the pinned donor; diff .work/tmp/cases.regenerated conformance/cases.tsv"

awk -F '\t' '
    /^#/ { next }
    NF != 7 { printf "check: cases.tsv line %d has %d fields\n", NR, NF > "/dev/stderr"; bad = 1; next }
    $6 !~ /^(candidate-static|candidate-dynamic|required|conditional|excluded)$/ { printf "check: cases.tsv line %d has disposition %s\n", NR, $6 > "/dev/stderr"; bad = 1 }
    ($6 == "excluded" || $6 == "conditional") && $7 == "" { printf "check: cases.tsv line %d lacks a reason\n", NR > "/dev/stderr"; bad = 1 }
    ($1 in seen) { printf "check: duplicate id %s\n", $1 > "/dev/stderr"; bad = 1 }
    { seen[$1] = 1 }
    END { exit bad }
' conformance/cases.tsv
jaq . conformance/tool-lock.json >/dev/null || fail "tool-lock.json is not valid JSON"
echo "check: ok"
