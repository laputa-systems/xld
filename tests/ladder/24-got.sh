#!/bin/sh
# Position-independent objects address data and calls through the GOT.
. "$(dirname "$0")/common.inc"

cc a -fPIC <<EOF
#include "sys.h"
extern int far_value; int far_call(int);
__attribute__((weak)) extern int absent;
int main(void) { return far_call(far_value) + (&absent ? 100 : 0); }
EOF
cc b -fPIC <<EOF
int far_value = 11;
int far_call(int x) { return x * 2 + 2; }
EOF
link -static -o out a.o b.o
run 24 ./out
