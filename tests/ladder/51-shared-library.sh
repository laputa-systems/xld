#!/bin/sh
# A shared library with a soname, called through the PLT and by data reference.
. "$(dirname "$0")/common.inc"

musl_cc lib -fPIC <<EOF
int exported = 30; static int calls;
__attribute__((visibility("hidden"))) int internal(void) { return ++calls; }
int entry(int x) { return x + exported + internal(); }
EOF
link -shared -soname libentry.so.1 -o libentry.so.1 lib.o
llvm-readelf -d libentry.so.1 | grep -q 'SONAME.*libentry.so.1' || fail "no soname"
llvm-nm -D libentry.so.1 >names
grep -q ' T entry$' names || fail "entry is not exported"
if grep -q internal names; then fail "a hidden symbol is exported"; fi
musl_cc main -fPIE <<EOF
extern int exported; int entry(int);
int main(void) { exported = 40; return entry(10); }
EOF
loader=$SYSROOT/lib/ld-musl-$MACHINE.so.1
link -pie -dynamic-linker "$loader" -rpath "$PWD" -o out "$SYSROOT/usr/lib/Scrt1.o" "$SYSROOT/usr/lib/crti.o" main.o ./libentry.so.1 -L"$SYSROOT/usr/lib" -lc "$SYSROOT/usr/lib/crtn.o"
run 51 ./out
