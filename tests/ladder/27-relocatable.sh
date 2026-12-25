#!/bin/sh
# -r combines objects into one that still links.
. "$(dirname "$0")/common.inc"

cc a <<EOF
#include "sys.h"
int part(void); static int own = 20;
int main(void) { return part() + own; }
EOF
cc b <<EOF
static int own = 7;
int part(void) { return *(volatile int *)&own; }
EOF
link -r -o both.o a.o b.o
[ "$(llvm-readelf -h both.o | awk '/Type:/ { print $2 }')" = REL ] || fail "-r did not write a relocatable object"
link -static -o out both.o
run 27 ./out
