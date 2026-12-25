#!/bin/sh
# --defsym and --undefined.
. "$(dirname "$0")/common.inc"

cc a <<EOF
#include "sys.h"
extern char fixed[]; int renamed(void);
int real(void) { return 20; }
int main(void) { return (int)(long)fixed + renamed(); }
EOF
cc pulled <<EOF
const char marker[] = "PULLED-MARKER";
int pulled(void) { return marker[0]; }
EOF
llvm-ar rcs lib.a pulled.o
link -static --defsym=fixed=8 --defsym renamed=real -u pulled -o out a.o lib.a
run 28 ./out
grep -q PULLED-MARKER out || fail "-u did not pull the archive member"
