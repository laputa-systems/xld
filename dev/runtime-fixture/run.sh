#!/bin/sh
# Runs the runtime-fixture static link in the lab: mold and xld on the same object closure,
# with timing, peak RSS, semantic comparison and runtime behavior comparison.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
WORK=$ROOT/.work/tmp/runtime-fixture
if [ ! -d "$WORK/objects" ]; then
    sh "$ROOT/dev/runtime-fixture/prepare.sh" >&2
fi
sh "$ROOT/dev/runtime-fixture/verify.sh" "$ROOT/dev/runtime-fixture/inputs.tsv" "$WORK/objects" >&2
exec sh "$ROOT/dev/lab.sh" sh -c 'sh dev/lab/tools.sh check && exec xsh dev/runtime-fixture/run.xsh --'
