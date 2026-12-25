#!/bin/sh
# A value that does not fit its field fails the link.
. "$(dirname "$0")/common.inc"

cc a <<EOF
#include "sys.h"
extern char here[];
int main(void) { return (int)(long)here == 0x1234 ? 3 : 4; }
EOF
field() {
    asm "$1" <<EOF2
    .globl here
    .set here, $2
    .data
    .reloc ., $3, here
    .long 0
EOF2
}
case "$MACHINE" in x86_64) kind=R_X86_64_32 ;; *) kind=R_AARCH64_ABS32 ;; esac
field near 0x1234 $kind
field far 0x123456789 $kind
link -static -o out a.o near.o
run 3 ./out
refuse 'relocation.*(out of range|does not fit)|(out of range|does not fit)' -static a.o far.o
