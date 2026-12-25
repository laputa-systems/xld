#!/bin/sh
# Truncated and corrupted objects are refused without a crash or an output.
. "$(dirname "$0")/common.inc"

cc a <<EOF
#include "sys.h"
int main(void) { return 11; }
EOF
link -static -o out a.o
run 11 ./out
size=$(wc -c <a.o)
for keep in 0 1 17 63 64 200 $((size / 2)) $((size - 1)); do
    head -c "$keep" a.o >cut.o
    status=0
    ./ld -m "$EMULATION" -static -o bad cut.o >/dev/null 2>cut.err || status=$?
    [ "$status" -eq 1 ] || { cat cut.err; fail "an object cut to $keep bytes gave status $status"; }
    [ ! -e bad ] || fail "an object cut to $keep bytes left an output"
done
