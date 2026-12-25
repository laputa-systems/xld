#!/bin/sh
# The common absolute and PC-relative data relocations.
. "$(dirname "$0")/common.inc"

cc a <<EOF
#include "sys.h"
extern const int offset32; extern const long offset64; extern const unsigned word32; extern char *const word64;
extern char target[]; extern const char base32[], base64[];
int main(void) {
  if (base32 + offset32 != target) return 1;
  if (base64 + offset64 != target) return 2;
  if (word32 != (unsigned)(long)target) return 3;
  if (word64 != target + 8) return 4;
  return 5;
}
EOF
asm b <<EOF
    .data
    .globl target
target: .quad 1, 2
    .section .rodata,"a"
    .globl offset32, base32, offset64, base64, word32, word64
    .balign 8
base32:
offset32: .long target - .
word32: .long target
base64:
offset64: .quad target - .
word64: .quad target + 8
EOF
link -static -o out a.o b.o
run 5 ./out
