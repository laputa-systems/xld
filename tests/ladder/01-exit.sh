#!/bin/sh
# One object, no relocations.
. "$(dirname "$0")/common.inc"

asm a <<EOF
    .globl _start
    .text
_start:
$(case "$MACHINE" in x86_64) printf 'mov $60, %%eax\nmov $42, %%edi\nsyscall\n' ;; *) printf 'mov x8, #93\nmov x0, #42\nsvc #0\n' ;; esac)
EOF
link -static -o out a.o
run 42 ./out
