#!/bin/sh
# Symbols the linker defines: __bss_start, _end, _etext, _edata, __ehdr_start.
. "$(dirname "$0")/common.inc"

cc a <<EOF
#include "sys.h"
extern char __bss_start[], _end[], _etext[], _edata[], __ehdr_start[];
int data = 1; char zero[100];
int main(void) {
  if (__ehdr_start[0] != 0x7f || __ehdr_start[1] != 'E') return 1;
  if ((char *)main >= _etext) return 2;
  if ((char *)&data >= _edata) return 3;
  if (zero < __bss_start || zero + 100 > _end) return 4;
  return 19;
}
EOF
link -static -o out a.o
run 19 ./out
