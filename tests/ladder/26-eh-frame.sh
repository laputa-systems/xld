#!/bin/sh
# .eh_frame is merged and --eh-frame-hdr adds a sorted search table.
. "$(dirname "$0")/common.inc"

cc a -funwind-tables -fasynchronous-unwind-tables <<EOF
#include "sys.h"
int helper(int);
int main(void) { return helper(25); }
EOF
cc b -funwind-tables -fasynchronous-unwind-tables <<EOF
int helper(int x) { return x + 1; }
int spare(int x) { return x + 2; }
EOF
link -static --eh-frame-hdr -o out a.o b.o
run 26 ./out
llvm-readelf -l out | grep -q GNU_EH_FRAME || fail "no PT_GNU_EH_FRAME"
llvm-readelf --unwind out >unwind
[ "$(grep -c 'initial_location' unwind)" -ge 4 ] || fail "the search table lacks entries"
llvm-dwarfdump --eh-frame out | grep -q 'FDE' || fail "no frame descriptions"
