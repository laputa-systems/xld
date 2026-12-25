#!/bin/sh
# Negative controls: check.sh must reject a tampered manifest, a duplicate id and an unreasoned exclusion.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
backup=.work/tmp/cases.original
cp conformance/cases.tsv "$backup"
trap 'mv "$backup" conformance/cases.tsv' EXIT

expect_failure() {
    if sh dev/check.sh >/dev/null 2>&1; then echo "controls: check accepted: $1" >&2; exit 1; fi
    cp "$backup" conformance/cases.tsv
    echo "controls: rejected: $1"
}

awk 'BEGIN { FS = OFS = "\t" } NR == 2 { $4 = "0000000000000000000000000000000000000000000000000000000000000000" } { print }' "$backup" > conformance/cases.tsv
expect_failure "altered fixture hash"

sed -n '1,2p;2p;3,$p' "$backup" > conformance/cases.tsv
expect_failure "duplicate case id"

awk 'BEGIN { FS = OFS = "\t" } /\texcluded\t/ && !done { $7 = ""; done = 1 } { print }' "$backup" > conformance/cases.tsv
expect_failure "exclusion without a reason"
