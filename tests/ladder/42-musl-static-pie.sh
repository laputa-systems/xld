#!/bin/sh
# A static PIE: ET_DYN, relocates itself, no interpreter.
. "$(dirname "$0")/common.inc"

musl_cc a -fPIE <<EOF
#include <stdio.h>
static int value = 42; static int *pointer = &value; static const char *const names[] = {"static", "pie"};
int main(void) { printf("%s %s\n", names[0], names[1]); return *pointer; }
EOF
link -static -pie --no-dynamic-linker -z text -o out "$SYSROOT/usr/lib/rcrt1.o" "$SYSROOT/usr/lib/crti.o" a.o --start-group "$SYSROOT/usr/lib/libc.a" "$SYSROOT/gcc/libgcc.a" --end-group "$SYSROOT/usr/lib/crtn.o"
run 42 ./out
prints "static pie"
[ "$(llvm-readelf -h out | awk '/Type:/ { print $2 }')" = DYN ] || fail "not position independent"
llvm-readelf -l out >segments
if grep -q INTERP segments; then fail "a static PIE names an interpreter"; fi
grep -q GNU_RELRO segments || fail "no RELRO segment"
if llvm-readelf -d out | grep -q NEEDED; then fail "a static PIE needs a library"; fi
