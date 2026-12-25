#!/bin/sh
# One copy of each COMDAT group is kept.
. "$(dirname "$0")/common.inc"

for part in one two; do
    asm $part <<EOF
    .section .text.shared,"axG",@progbits,shared,comdat
    .weak shared
shared:
    .fill 65536, 1, 0
    .data
    .balign 8
    .globl $part
$part:
    .quad shared
EOF
done
cc main <<EOF
#include "sys.h"
extern long one, two;
int main(void) { return one == two ? 8 : 9; }
EOF
link -static -o out main.o one.o two.o
run 8 ./out
[ "$(wc -c <out)" -lt 131072 ] || fail "both copies of the group were kept"
