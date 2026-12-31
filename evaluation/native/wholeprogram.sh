#!/bin/sh
# Whole-program native gate: packages the unchanged xld linker with `native-lex package`, builds
# the generated native-program (so translator output that fails borrow checking or does not
# compile fails here), and optionally runs the x86_64 runtime fixture through it against the
# interpreter. Reuses the existing harness (dev/runtime-fixture, evaluation/native) and runs
# outside the correctness gates. Intended to be invoked by the XSH compiler team's CI per XSH PR;
# the XSH side owns the translator, this script owns the downstream acceptance check.
#
# Environment:
#   XSH_REPO   XSH checkout to build the translator from (required; a commit or branch is checked out there)
#   XSH_REF    revision to check out in XSH_REPO (default: origin/master of that checkout)
#   XLD_REPO   xld checkout whose src/main.xsh is packaged (default: this checkout)
#   GATE_IMAGE xsh-test image used to build native-lex and native-program (required, e.g. xsh-test:<tag>)
#   GATE_RUN_IMAGE image for the fixture run (default: GATE_IMAGE); it must provide `xsh` on PATH
#                  and /opt/xsh/xsh (an xld-lab image, which xsh-test does not carry)
#   GATE_TARGET host directory for the cargo target cache (required for incremental builds)
#   GATE_WORK  host directory for the chain logs and outputs (default: $XLD_REPO/.work/tmp/native-gate)
#   GATE_FIXTURE  run the fixture (1, default) or only check that the generated program compiles (0)
#   GATE_HYBRID   package with `--hybrid` (1) instead of the default translation (0, default); the
#                 package log must then show a `boundaries:` line
# Exit: 0 compiled and (if GATE_FIXTURE=1) ran with identical output SHA; 1 otherwise.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
XLD=${XLD_REPO:-$ROOT}
XSH=${XSH_REPO:?XSH_REPO is required}
IMG=${GATE_IMAGE:?GATE_IMAGE is required}
RUN_IMG=${GATE_RUN_IMAGE:-$IMG}
TARGET=${GATE_TARGET:?GATE_TARGET is required}
WORK=${GATE_WORK:-$XLD/.work/tmp/native-gate}
FIXTURE=${GATE_FIXTURE:-1}
HYBRID=${GATE_HYBRID:-0}
REF=${XSH_REF:-origin/master}

mkdir -p "$WORK"
[ -d "$XSH/.git" ] || { echo "native-gate: XSH_REPO is not a git checkout: $XSH" >&2; exit 2; }
[ -s "$XLD/src/main.xsh" ] || { echo "native-gate: no xld source at $XLD/src/main.xsh" >&2; exit 2; }

cd "$XSH"
git fetch -q origin
FULL=$(git rev-parse "$REF")
WT="$XSH/.work/wt/native-gate"
[ -d "$WT" ] || git worktree add -q --detach "$WT" "$FULL"
git -C "$WT" checkout -q --detach "$FULL"
echo "native-gate: xsh $FULL, xld $(git -C "$XLD" rev-parse --short=12 HEAD 2>/dev/null || echo unknown)"

run() { docker run --rm --pids-limit 4096 --security-opt no-new-privileges "$@"; }
BASE_ARGS="-v $WT:/work -v $TARGET:/work/target -e XSH_CODEGEN=llvm -e XSH_LIBC=musl -e XSH_SOURCE_REVISION=$FULL"

echo "native-gate: building native-lex $(date -u +%H:%M:%S)"
# shellcheck disable=SC2086
run $BASE_ARGS --entrypoint sh "$IMG" -c "cd /work && cargo build --locked --profile verification --features native-lex --bin native-lex --target x86_64-unknown-linux-musl" > "$WORK/native-lex.log" 2>&1
LEX="$TARGET/x86_64-unknown-linux-musl/verification/native-lex"
[ -x "$LEX" ] || { echo "native-gate: native-lex missing after build" >&2; exit 1; }

rm -rf "$WORK/package"
mkdir -p "$WORK/package"
echo "native-gate: packaging xld src/main.xsh $(date -u +%H:%M:%S)"
if [ "$HYBRID" = "1" ]; then
    "$LEX" package --hybrid "$XLD/src/main.xsh" "$WORK/package" > "$WORK/package.log" 2>&1 || { echo "native-gate: hybrid package failed" >&2; tail -5 "$WORK/package.log" >&2; exit 1; }
    grep -m1 '^compiled:' "$WORK/package.log" || true
    grep -m1 '^boundaries:' "$WORK/package.log" || { echo "native-gate: hybrid package printed no boundaries line" >&2; exit 1; }
else
    "$LEX" package "$XLD/src/main.xsh" "$WORK/package" > "$WORK/package.log" 2>&1 || { echo "native-gate: package failed" >&2; tail -5 "$WORK/package.log" >&2; exit 1; }
    grep -m1 '^compiled:' "$WORK/package.log" || true
fi
[ -s "$WORK/package/compiled.rs" ] || { echo "native-gate: package produced no compiled.rs" >&2; exit 1; }

echo "native-gate: building native-program $(date -u +%H:%M:%S)"
# shellcheck disable=SC2086
if ! run $BASE_ARGS -v "$WORK/package:/native-program:ro" -e XSH_NATIVE_PROGRAM=/native-program --entrypoint sh "$IMG" -c "cd /work && cargo build --locked --profile verification --features native-lex --bin native-program --target x86_64-unknown-linux-musl" > "$WORK/native-program.log" 2>&1; then
    echo "native-gate: native-program failed to compile from xld's compiled.rs:" >&2
    grep -E '^error' "$WORK/native-program.log" | head -10 >&2
    tail -3 "$WORK/native-program.log" >&2
    echo "native-gate: FAIL (xsh $FULL)" >&2
    exit 1
fi
NATIVE="$TARGET/x86_64-unknown-linux-musl/verification/native-program"
[ -x "$NATIVE" ] || { echo "native-gate: native-program missing after build" >&2; exit 1; }
echo "native-gate: native-program compiles ($(stat -c %s "$NATIVE" 2>/dev/null || wc -c < "$NATIVE") bytes)"

if [ "$FIXTURE" = "1" ] && [ -d "$XLD/.work/tmp/runtime-fixture/objects-x86_64" ]; then
    echo "native-gate: fixture run $(date -u +%H:%M:%S)"
    cp "$NATIVE" "$WORK/package/xld-native"
    rm -f "$WORK/bench.tsv"
    run --network none --pids-limit 4096 --memory 16g -v "$XLD:/xld" -v "$WORK/package:/native:ro" -v "$XLD/.work/tmp/runtime-fixture/objects-x86_64:/xld/.work/tmp/runtime-fixture/objects-x86_64:ro" "$RUN_IMG" xsh /xld/evaluation/native/bench.xsh -- x86_64 1 /xld/.work/tmp/native-gate-bench.tsv /native/xld-native /opt/xsh/xsh /xld/src/main.xsh > "$WORK/bench.log" 2>&1 || { echo "native-gate: fixture bench failed" >&2; tail -5 "$WORK/bench.log" >&2; exit 1; }
    cp "$XLD/.work/tmp/native-gate-bench.tsv" "$WORK/bench.tsv"
    if ! awk -F '\t' '$1 == "run" { sha[$3] = $0 } END { split(sha["interpreter"], a, "sha256="); split(sha["native"], b, "sha256="); split(a[2], x, "\t"); split(b[2], y, "\t"); if (x[1] == "" || y[1] == "" || x[1] != y[1]) exit 1 }' "$WORK/bench.tsv"; then
        echo "native-gate: native output SHA differs from the interpreter's" >&2
        exit 1
    fi
    awk -F '\t' '$1 == "run" { print "native-gate: " $3 " exit=" $6 " wall_ms=" $8 " user_ms=" $9 " max_rss=" $12 }' "$WORK/bench.tsv"
    echo "native-gate: fixture output SHA identical"
fi
echo "native-gate: OK (xsh $FULL)"
