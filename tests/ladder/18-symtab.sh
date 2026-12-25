#!/bin/sh
# The output has a symbol table with final addresses, and -s leaves it out.
. "$(dirname "$0")/common.inc"

cc a <<EOF
#include "sys.h"
static int hidden_one(void) { return 2; }
int (*volatile pointer)(void) = hidden_one;
int visible = 4;
int main(void) { return pointer() + visible; }
EOF
link -static -o out a.o
run 6 ./out
llvm-nm out >names
grep -q ' D visible$' names || fail "visible is missing or not data"
grep -q ' t hidden_one$' names || fail "hidden_one is missing or not local code"
[ "0x$(awk '$3 == "_start" { print $1 }' names)" = "$(llvm-readelf -h out | awk '/Entry point/ { printf "0x%016x", strtonum($4) }')" ] || [ "$(awk '$3 == "_start" { print $1 }' names | sed 's/^0*//')" = "$(llvm-readelf -h out | awk '/Entry point/ { print $4 }' | sed 's/^0x//')" ] || fail "_start is not the entry point"
llvm-readelf -S out | grep -q ' .text ' || fail "no .text section header"
link -static -s -o stripped a.o
run 6 ./stripped
[ -z "$(llvm-nm stripped 2>/dev/null)" ] || fail "-s kept symbols"
