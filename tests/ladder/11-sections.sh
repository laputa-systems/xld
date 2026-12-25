#!/bin/sh
# Per-function sections, large alignments and user-named sections.
. "$(dirname "$0")/common.inc"

cc a -ffunction-sections -fdata-sections <<EOF
#include "sys.h"
__attribute__((aligned(256))) int wide = 5;
__attribute__((section("custom_data"))) int named = 6;
__attribute__((section("custom_text"))) int twice(int x) { return x * 2; }
const __attribute__((aligned(64))) int fixed = 7;
int main(void) {
  if ((long)&wide % 256 || (long)&fixed % 64) return 1;
  return twice(wide + named + *(volatile const int *)&fixed);
}
EOF
link -static -o out a.o
run 36 ./out
