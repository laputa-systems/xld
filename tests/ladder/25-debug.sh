#!/bin/sh
# Debug sections are kept and relocated.
. "$(dirname "$0")/common.inc"

cc a -g <<EOF
#include "sys.h"
int helper(int x) { return x + 1; }
int main(void) { return helper(24); }
EOF
cc b -g <<EOF
int elsewhere(int x) { return x - 1; }
EOF
link -static -o out a.o b.o
run 25 ./out
address=$(llvm-objdump -t out | awk '$NF == "elsewhere" { print $1 }')
[ -n "$address" ] || fail "no symbol for elsewhere"
llvm-symbolizer --obj=out "0x$address" >where
grep -q '^elsewhere$' where || fail "the address of elsewhere does not map back to it"
grep -q '<stdin>:1:' where || fail "the address of elsewhere has no source line"
link -static --strip-debug -o small a.o b.o
if llvm-readelf -S small | grep -q debug_info; then fail "--strip-debug kept debug sections"; fi
llvm-nm small | grep -q ' elsewhere$' || fail "--strip-debug dropped the symbol table"
