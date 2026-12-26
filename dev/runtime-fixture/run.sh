#!/bin/sh
# Runs the runtime-fixture static link in the lab: mold and xld on the same object closure,
# with timing, peak RSS, semantic comparison and runtime behavior comparison.
# Usage: TARGET=aarch64|x86_64 sh dev/runtime-fixture/run.sh (default aarch64).
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
TARGET=${TARGET:-aarch64}
case "$TARGET" in
    aarch64) OBJECTS=$ROOT/.work/tmp/runtime-fixture/objects-aarch64 MANIFEST=$ROOT/dev/runtime-fixture/inputs.tsv ;;
    x86_64) OBJECTS=$ROOT/.work/tmp/runtime-fixture/objects-x86_64 MANIFEST=$ROOT/dev/runtime-fixture/inputs.x86_64.tsv ;;
    *) echo "run: unknown TARGET: $TARGET" >&2; exit 2 ;;
esac
if [ ! -d "$OBJECTS" ]; then
    TARGET="$TARGET" sh "$ROOT/dev/runtime-fixture/prepare.sh" >&2
fi
sh "$ROOT/dev/runtime-fixture/verify.sh" "$MANIFEST" "$OBJECTS" >&2
exec sh "$ROOT/dev/lab.sh" sh -c "sh dev/lab/tools.sh check && exec xsh dev/runtime-fixture/run.xsh -- $TARGET"
