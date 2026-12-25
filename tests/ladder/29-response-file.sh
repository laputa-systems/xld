#!/bin/sh
# @FILE reads arguments, with quoting, and a file that names itself is refused.
. "$(dirname "$0")/common.inc"

cc a <<EOF
#include "sys.h"
int main(void) { return 29; }
EOF
mv a.o 'with space.o'
printf '%s\n' "-static -o out" "'with space.o'" >args
link @args
run 29 ./out
printf '@loop\n' >loop
status=0
./ld -m "$EMULATION" @loop 2>loop.err || status=$?
[ "$status" -eq 1 ] || fail "a recursive response file gave status $status"
