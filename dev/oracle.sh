#!/bin/sh
# Oracle capture and replay on the Linux host. capture NAME records the pinned donor mold's exit status, output digest and structural digests for a fixture; replay NAME reruns it and requires an identical record.
# Usage: oracle.sh capture|replay NAME   (needs .work/donor-target/release/mold, as, readelf)
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
MOLD=$ROOT/.work/donor-target/release/mold
mode=${1:?mode}
name=${2:?fixture name}
fixture=$ROOT/conformance/oracle/fixtures/$name.s
record=$ROOT/conformance/oracle/$name.record
work=$ROOT/.work/tmp/oracle-$name

fail() { echo "oracle: $*" >&2; exit 1; }
[ -x "$MOLD" ] || fail "donor mold not built: $MOLD"
[ -f "$fixture" ] || fail "no fixture $fixture"
case "$name" in *-amd64) arch=elf_x86_64 ;; *-arm64) arch=aarch64linux ;; *) fail "fixture name must end in -amd64 or -arm64" ;; esac

rm -rf "$work"; mkdir -p "$work"
as -o "$work/a.o" "$fixture"

donor_commit=$("$MOLD" --version | sed -n 's/^mold [^ ]* (\([0-9a-f]*\);.*/\1/p')
status=0
"$MOLD" -m "$arch" -static -o "$work/out" "$work/a.o" >"$work/stdout" 2>"$work/stderr" || status=$?

{
    echo "donor_commit $donor_commit"
    echo "mold_sha256 $(sha256sum "$MOLD" | cut -d' ' -f1)"
    echo "fixture_sha256 $(sha256sum "$fixture" | cut -d' ' -f1)"
    echo "input_object_sha256 $(sha256sum "$work/a.o" | cut -d' ' -f1)"
    echo "exit_status $status"
    echo "stderr_sha256 $(sha256sum "$work/stderr" | cut -d' ' -f1)"
    if [ "$status" -eq 0 ]; then
        echo "output_sha256 $(sha256sum "$work/out" | cut -d' ' -f1)"
        echo "segments_sha256 $(readelf -lW "$work/out" | sha256sum | cut -d' ' -f1)"
        echo "sections_sha256 $(readelf -SW "$work/out" | sha256sum | cut -d' ' -f1)"
        echo "symbols_sha256 $(readelf -sW "$work/out" | sha256sum | cut -d' ' -f1)"
        "$work/out" || run=$?
        echo "run_exit ${run:-0}"
    fi
} >"$work/record"

case "$mode" in
    capture) mv "$work/record" "$record"; echo "oracle: captured $name" ;;
    replay)
        [ -f "$record" ] || fail "no record for $name"
        cmp -s "$work/record" "$record" || { diff "$record" "$work/record" >&2 || true; fail "replay of $name differs from its record"; }
        echo "oracle: replayed $name" ;;
    *) fail "unknown mode $mode" ;;
esac
