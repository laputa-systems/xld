#!/bin/sh
# A dynamic PIE against the musl loader.
. "$(dirname "$0")/common.inc"

musl_cc a -fPIE <<EOF
#include <stdio.h>
#include <errno.h>
int main(void) { errno = 0; fprintf(stdout, "dynamic %d\n", errno); return 50; }
EOF
loader=$SYSROOT/lib/ld-musl-$MACHINE.so.1
link -pie -dynamic-linker "$loader" -z now -o out "$SYSROOT/usr/lib/Scrt1.o" "$SYSROOT/usr/lib/crti.o" a.o -L"$SYSROOT/usr/lib" -lc "$SYSROOT/gcc/libgcc.a" "$SYSROOT/usr/lib/crtn.o"
run 50 ./out
prints "dynamic 0"
llvm-readelf -l out | grep -q "interpreter: $loader" || fail "wrong interpreter"
llvm-readelf -d out >dynamic
grep -q 'NEEDED.*libc' dynamic || fail "libc is not needed"
grep -q -E 'BIND_NOW|NOW' dynamic || fail "-z now was lost"
