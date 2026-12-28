#!/bin/sh
# Native code-quality ratchet: packages the six Rust-parity kernels (evaluation/native/quality) with
# the XSH `native-lex package`, builds the generated native-program and the Rust parity binary, runs
# the interpreter, the native-program and Rust in alternating rounds in the lab, and compares the
# run with conformance/quality.tsv. Exit status and printed checksums (identical across the three
# engines and the baseline) plus the native user-CPU bound gate the ratchet; the interpreter column
# is reported. Runs outside the correctness gates and never edits the ledgers.
#
# Environment:
#   XSH_REPO       XSH checkout to build native-lex and native-program from (required)
#   XSH_REF        revision to check out in XSH_REPO (default: origin/master there)
#   QUALITY_IMAGE  xsh-test image for the cargo and rustc builds (required, e.g. xsh-test:<tag>)
#   QUALITY_TARGET cargo target cache directory (required for incremental builds)
# Usage: sh dev/quality.sh [--rounds N] [--record]
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
ROUNDS=3
MODE=ratchet
while [ "$#" -gt 0 ]; do
    case "$1" in
        --rounds) ROUNDS=$2; shift 2 ;;
        --record) MODE=record; shift ;;
        *) echo "quality: unknown argument: $1" >&2; exit 2 ;;
    esac
done
if [ "$(uname -m)" != "x86_64" ]; then
    echo "quality: only x86_64 is wired for the native-program and parity builds" >&2
    exit 2
fi
TARGET=x86_64
XSH=${XSH_REPO:?XSH_REPO is required}
IMG=${QUALITY_IMAGE:?QUALITY_IMAGE is required}
CACHE=${QUALITY_TARGET:?QUALITY_TARGET is required}
REF=${XSH_REF:-origin/master}
WORK=$ROOT/.work/tmp/native-quality-build
BIN=$ROOT/.work/tmp/native-quality-bin
OUT=$ROOT/.work/tmp/native-quality-out
mkdir -p "$WORK" "$BIN" "$OUT"

[ -d "$XSH/.git" ] || { echo "quality: XSH_REPO is not a git checkout: $XSH" >&2; exit 2; }
cd "$XSH"
git fetch -q origin
FULL=$(git rev-parse "$REF")
WT="$XSH/.work/wt/native-quality"
[ -d "$WT" ] || git worktree add -q --detach "$WT" "$FULL"
git -C "$WT" checkout -q --detach "$FULL"
echo "quality: xsh $FULL, xld $(git -C "$ROOT" rev-parse --short=12 HEAD 2>/dev/null || echo unknown)"

run() { docker run --rm --pids-limit 4096 --security-opt no-new-privileges "$@"; }
BASE_ARGS="-v $WT:/work -v $CACHE:/work/target -e XSH_CODEGEN=llvm -e XSH_LIBC=musl -e XSH_SOURCE_REVISION=$FULL"

echo "quality: building native-lex $(date -u +%H:%M:%S)"
# shellcheck disable=SC2086
run $BASE_ARGS --entrypoint sh "$IMG" -c "cd /work && cargo build --locked --profile verification --features native-lex --bin native-lex --target x86_64-unknown-linux-musl" > "$WORK/native-lex.log" 2>&1
LEX="$CACHE/x86_64-unknown-linux-musl/verification/native-lex"
[ -x "$LEX" ] || { echo "quality: native-lex missing after build" >&2; exit 1; }

rm -rf "$WORK/package"
mkdir -p "$WORK/package"
"$LEX" package "$ROOT/evaluation/native/quality/kernels.xsh" "$WORK/package" > "$WORK/package.log" 2>&1 || { echo "quality: package failed" >&2; tail -5 "$WORK/package.log" >&2; exit 1; }
grep -m1 '^compiled:' "$WORK/package.log" || true
[ -s "$WORK/package/compiled.rs" ] || { echo "quality: package produced no compiled.rs" >&2; exit 1; }

echo "quality: building native-program $(date -u +%H:%M:%S)"
# shellcheck disable=SC2086
run $BASE_ARGS -v "$WORK/package:/native-program:ro" -e XSH_NATIVE_PROGRAM=/native-program --entrypoint sh "$IMG" -c "cd /work && cargo build --locked --profile verification --features native-lex --bin native-program --target x86_64-unknown-linux-musl" > "$WORK/native-program.log" 2>&1 || {
    echo "quality: native-program failed to compile:" >&2
    grep -E '^error' "$WORK/native-program.log" | head -5 >&2
    tail -3 "$WORK/native-program.log" >&2
    exit 1
}
NATIVE="$CACHE/x86_64-unknown-linux-musl/verification/native-program"
[ -x "$NATIVE" ] || { echo "quality: native-program missing after build" >&2; exit 1; }

echo "quality: building parity $(date -u +%H:%M:%S)"
# The container writes as root; clear its previous parity and set the mode there so the host
# user never needs to touch a root-owned file.
run -v "$BIN:/out" --entrypoint sh "$IMG" -c 'rm -f /out/parity' > /dev/null 2>&1 || true
run -v "$ROOT/evaluation/native/quality:/quality:ro" -v "$BIN:/out" --entrypoint sh "$IMG" -c \
    'R=$(command -v rustc || ls /root/.rustup/toolchains/*/bin/rustc 2>/dev/null | head -1); "$R" -O --target x86_64-unknown-linux-musl -C linker=clang /quality/parity.rs -o /out/parity && chmod 755 /out/parity' > "$WORK/parity.log" 2>&1 || {
    echo "quality: parity failed to build" >&2
    tail -5 "$WORK/parity.log" >&2
    exit 1
}
[ -x "$BIN/parity" ] || { echo "quality: parity missing after build" >&2; exit 1; }
cp "$NATIVE" "$BIN/xld-native-quality"
chmod 755 "$BIN/xld-native-quality"

COMBINED=$ROOT/.work/tmp/quality-$TARGET.tsv
printf '# target\t%s\n' "$TARGET" > "$COMBINED"
for item in search:1000000 adler:30 wordmix:1000000 listsum:1000 elfread:1000000 merge:10000; do
    kernel=${item%%:*}
    count=${item##*:}
    rm -f "$OUT/$kernel-$TARGET.tsv"
    echo "quality: run $kernel count=$count $(date -u +%H:%M:%S)"
    sh "$ROOT/dev/lab.sh" sh -c "exec xsh evaluation/native/quality/run.xsh -- $kernel $count $ROUNDS /xld/.work/tmp/native-quality-out/$kernel-$TARGET.tsv /xld/.work/tmp/native-quality-bin/xld-native-quality /xld/.work/tmp/native-quality-bin/parity"
    [ -s "$OUT/$kernel-$TARGET.tsv" ] || { echo "quality: $kernel produced no rows" >&2; exit 1; }
    cat "$OUT/$kernel-$TARGET.tsv" >> "$COMBINED"
    if [ "$MODE" = record ]; then
        mkdir -p "$ROOT/evaluation/native/quality/results"
        cp "$OUT/$kernel-$TARGET.tsv" "$ROOT/evaluation/native/quality/results/$kernel-$TARGET.tsv"
    fi
done

XSH_BIN=$ROOT/.work/tools/xsh
if [ "$MODE" = record ]; then
    "$XSH_BIN" "$ROOT/dev/quality-report.xsh" -- record "$ROOT/conformance/quality.tsv" "$COMBINED" "$ROUNDS"
else
    "$XSH_BIN" "$ROOT/dev/quality-report.xsh" -- ratchet "$ROOT/conformance/quality.tsv" "$COMBINED" "$ROUNDS"
fi
