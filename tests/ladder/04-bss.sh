#!/bin/sh
# Zero-initialized data takes memory, not file space.
. "$(dirname "$0")/common.inc"

cc a <<EOF
#include "sys.h"
static char big[1 << 20];
static int guard = 5;
int zeros[1000];
int main(void) {
  for (unsigned i = 0; i < sizeof big; i += 4096) if (big[i]) return 1;
  big[sizeof big - 1] = 3; zeros[999] = 4;
  return big[sizeof big - 1] + zeros[999] + zeros[0] + guard;
}
EOF
link -static -o out a.o
run 12 ./out
[ "$(wc -c <out)" -lt 300000 ] || fail "zero-filled data was written to the file"
