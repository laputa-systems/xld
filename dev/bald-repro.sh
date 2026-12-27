#!/bin/sh
# Evaluation lane for Bald (kevinheavey/bald): a pinned research reference and performance competitor,
# never a donor or oracle. Runs outside the correctness gates and never edits the ledgers.
# Usage: sh dev/bald-repro.sh pins
#        sh dev/bald-repro.sh measure [ROUNDS] [xld]
# measure needs the bald-elf binary at .work/tmp/bald-elf, built from the benchmark pin in
# evaluation/bald/pins.tsv, and runs mold, bald-elf and (with xld) xld on the runtime fixture inside
# the lab, writing .work/tmp/bald-repro-<target>.tsv with the pin in its header.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
PINS=evaluation/bald/pins.tsv

pins() {
    awk -F '\t' '
        /^#/ || NF == 0 { next }
        {
            n++
            if (NF != 5) { print "bald-repro: pins line " NR " needs 5 fields" > "/dev/stderr"; bad = 1; next }
            if ($1 != "benchmark" && $1 != "research") { print "bald-repro: bad role: " $1 > "/dev/stderr"; bad = 1 }
            if ($2 != "kevinheavey/bald") { print "bald-repro: bad repository: " $2 > "/dev/stderr"; bad = 1 }
            if (length($3) != 40 || $3 !~ /^[0-9a-f]+$/) { print "bald-repro: bad revision: " $3 > "/dev/stderr"; bad = 1 }
            if (length($4) != 10 || $4 !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) { print "bald-repro: bad date: " $4 > "/dev/stderr"; bad = 1 }
            if ($5 == "") { print "bald-repro: empty purpose" > "/dev/stderr"; bad = 1 }
            if ($1 == "benchmark") { bench++; sha = $3 }
        }
        END {
            if (bad) exit 2
            if (bench != 1) { print "bald-repro: exactly one benchmark pin is required" > "/dev/stderr"; exit 2 }
            print "bald-repro: " n " pins, benchmark " sha
        }' "$PINS"
}

measure() {
    rounds=${1:-3}
    mode=${2:-mold-bald}
    case "$mode" in mold-bald | xld) ;; *) echo "bald-repro: second argument is xld or omitted" >&2; exit 2 ;; esac
    [ -s .work/tmp/bald-elf ] || { echo "bald-repro: .work/tmp/bald-elf is missing; build bald-elf from the benchmark pin" >&2; exit 2; }
    case "$(uname -m)" in
        arm64 | aarch64) target=aarch64 ;;
        x86_64) target=x86_64 ;;
        *) echo "bald-repro: no runtime fixture for $(uname -m)" >&2; exit 2 ;;
    esac
    [ -d ".work/tmp/runtime-fixture/objects-$target" ] || TARGET="$target" sh dev/runtime-fixture/prepare.sh >&2
    extra=
    [ "$mode" = xld ] && extra=xld
    sh dev/lab.sh xsh /xld/evaluation/bald/repro.xsh -- "$target" "$rounds" "/xld/.work/tmp/bald-repro-$target.tsv" $extra
    cat ".work/tmp/bald-repro-$target.tsv"
}

case "${1:-}" in
    pins) pins ;;
    measure) shift; measure "$@" ;;
    *) echo "usage: sh dev/bald-repro.sh pins | measure [ROUNDS] [xld]" >&2; exit 2 ;;
esac
