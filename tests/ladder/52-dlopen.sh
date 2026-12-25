#!/bin/sh
# A library loaded at run time, with thread-local data and a constructor.
. "$(dirname "$0")/common.inc"

musl_cc lib -fPIC <<EOF
static _Thread_local int count = 1; static int ready;
__attribute__((constructor)) static void setup(void) { ready = 50; }
int plugin(void) { return ready + ++count; }
EOF
link -shared -z relro -z now -o plugin.so lib.o
musl_cc main -fPIE <<EOF
#include <dlfcn.h>
int main(void) { void *handle = dlopen("./plugin.so", RTLD_NOW); if (!handle) return 1; int (*f)(void) = (int (*)(void))dlsym(handle, "plugin"); return f ? f() : 2; }
EOF
loader=$SYSROOT/lib/ld-musl-$MACHINE.so.1
link -pie -dynamic-linker "$loader" -o out "$SYSROOT/usr/lib/Scrt1.o" "$SYSROOT/usr/lib/crti.o" main.o -L"$SYSROOT/usr/lib" -lc "$SYSROOT/usr/lib/crtn.o"
run 52 ./out
