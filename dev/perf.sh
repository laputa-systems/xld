#!/bin/sh
# Runs paired mold and xld measurements of the runtime fixture in the lab and compares them with
# conformance/perf.tsv. Deterministic metrics (output identity, execution allocation counters, phase CPU
# ticks) gate the ratchet; wall time and RSS are reported paired.
# Usage: sh dev/perf.sh [--target aarch64|x86_64] [--rounds N] [--record]
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
TARGET=
ROUNDS=3
MODE=ratchet
while [ "$#" -gt 0 ]; do
    case "$1" in
        --target) TARGET=$2; shift 2 ;;
        --rounds) ROUNDS=$2; shift 2 ;;
        --record) MODE=record; shift ;;
        *) echo "perf: unknown argument: $1" >&2; exit 2 ;;
    esac
done
if [ -z "$TARGET" ]; then
    case "$(uname -m)" in
        arm64 | aarch64) TARGET=aarch64 ;;
        x86_64) TARGET=x86_64 ;;
        *) echo "perf: no runtime fixture target for $(uname -m)" >&2; exit 2 ;;
    esac
fi
case "$TARGET" in
    aarch64) OBJECTS=$ROOT/.work/tmp/runtime-fixture/objects-aarch64 MANIFEST=$ROOT/dev/runtime-fixture/inputs.tsv ;;
    x86_64) OBJECTS=$ROOT/.work/tmp/runtime-fixture/objects-x86_64 MANIFEST=$ROOT/dev/runtime-fixture/inputs.x86_64.tsv ;;
    *) echo "perf: unknown target: $TARGET" >&2; exit 2 ;;
esac
if [ ! -d "$OBJECTS" ] || ! sh "$ROOT/dev/runtime-fixture/verify.sh" "$MANIFEST" "$OBJECTS" >/dev/null 2>&1; then
    TARGET="$TARGET" sh "$ROOT/dev/runtime-fixture/prepare.sh" >&2
fi
sh "$ROOT/dev/lab.sh" sh -c "sh dev/lab/tools.sh check && exec xsh dev/runtime-fixture/perf.xsh -- $TARGET $ROUNDS /xld/.work/tmp/perf-$TARGET.tsv"
OUT=$ROOT/.work/tmp/perf-$TARGET.tsv
XSH=$ROOT/.work/tools/xsh
if [ "$MODE" = record ]; then
    "$XSH" "$ROOT/dev/perf-report.xsh" -- record "$ROOT/conformance/perf.tsv" "$OUT"
else
    "$XSH" "$ROOT/dev/perf-report.xsh" -- ratchet "$ROOT/conformance/perf.tsv" "$OUT"
fi
