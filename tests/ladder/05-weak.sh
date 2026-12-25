#!/bin/sh
# A strong definition replaces a weak one; an undefined weak symbol is null.
. "$(dirname "$0")/common.inc"

cc a <<EOF
#include "sys.h"
__attribute__((weak)) int pick(void) { return 1; }
__attribute__((weak)) int only(void) { return 30; }
__attribute__((weak)) extern int missing;
int main(void) { int *volatile p = &missing; return pick() + only() + (p ? 100 : 0); }
EOF
cc b <<EOF
int pick(void) { return 2; }
EOF
link -static -o out a.o b.o
run 32 ./out
link -static -o swapped b.o a.o
run 32 ./swapped
