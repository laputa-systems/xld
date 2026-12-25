#!/bin/sh
# --start-group, --whole-archive and their endings.
. "$(dirname "$0")/common.inc"

cc main <<EOF
#include "sys.h"
int a(void);
extern int seen __attribute__((weak));
int main(void) { return a() + (&seen ? 100 : 0); }
EOF
cc a <<EOF
int b(void);
int a(void) { return b() + 1; }
EOF
cc b <<EOF
int c(void);
int b(void) { return c() + 1; }
EOF
cc c <<EOF
int c(void) { return 1; }
EOF
cc seen <<EOF
int seen = 1;
EOF
llvm-ar rcs one.a a.o c.o
llvm-ar rcs two.a b.o seen.o
link -static -o out main.o --start-group one.a two.a --end-group
run 3 ./out
link -static -o whole main.o one.a --whole-archive two.a --no-whole-archive
run 103 ./whole
