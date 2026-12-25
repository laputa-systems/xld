#!/bin/sh
# Common symbols merge to the largest size and yield to a definition.
. "$(dirname "$0")/common.inc"

cc a -fcommon <<EOF
#include "sys.h"
int shared[4]; int settled;
int main(void) { for (int i = 0; i < 64; i++) if (shared[i]) return 1; shared[63] = 2; return shared[63] + settled; }
EOF
cc b -fcommon <<EOF
int shared[64]; int settled = 15;
EOF
link -static -o out a.o b.o
run 17 ./out
