#!/bin/sh
# Equal strings in mergeable sections become one.
. "$(dirname "$0")/common.inc"

for part in one two; do
    asm $part <<EOF
    .section .rodata.str1.1,"aMS",@progbits,1
.L0: .asciz "$part only"
.L1: .asciz "the same words"
    .data
    .balign 8
    .globl $part
$part: .quad .L1
EOF
done
cc main <<EOF
#include "sys.h"
extern const char *one, *two;
int main(void) { put(one); put("\n"); return one == two ? 23 : 24; }
EOF
link -static -o out main.o one.o two.o
run 23 ./out
prints "the same words"
[ "$(grep -c -a 'two only' out)" -eq 1 ] || fail "a distinct string was lost"
