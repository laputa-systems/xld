#!/bin/sh
# Archive members are used only when they define something needed.
. "$(dirname "$0")/common.inc"

cc main <<EOF
#include "sys.h"
int first(void);
int main(void) { return first(); }
EOF
cc first <<EOF
int second(void);
int first(void) { return second() + 1; }
EOF
cc second <<EOF
int second(void) { return 13; }
EOF
cc unused <<EOF
int not_defined_anywhere(void);
int unused(void) { return not_defined_anywhere(); }
EOF
llvm-ar rcs lib.a unused.o second.o first.o
link -static -o out main.o lib.a
run 14 ./out
link -static -o early lib.a main.o
run 14 ./early
