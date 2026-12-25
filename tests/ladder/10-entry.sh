#!/bin/sh
# -e and --entry choose the entry point.
. "$(dirname "$0")/common.inc"

cc a <<EOF
#include "sys.h"
int main(void) { return 1; }
__attribute__((noreturn)) void other(void) { syscall3(SYS_EXIT, 21, 0, 0); __builtin_unreachable(); }
EOF
link -static -e other -o out a.o
run 21 ./out
link -static --entry=other -o joined a.o
run 21 ./joined
