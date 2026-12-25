#!/bin/sh
# A C program with static musl.
. "$(dirname "$0")/common.inc"

musl_cc a <<EOF
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(int argc, char **argv) {
  char *copy = malloc(64); strcpy(copy, "static"); printf("hello %s %d %.2f\n", copy, argc, 1.5); free(copy); return 40;
}
EOF
link -static -o out "$SYSROOT/usr/lib/crt1.o" "$SYSROOT/usr/lib/crti.o" a.o --start-group "$SYSROOT/usr/lib/libc.a" "$SYSROOT/gcc/libgcc.a" --end-group "$SYSROOT/usr/lib/crtn.o"
run 40 ./out
prints "hello static 1 1.50"
