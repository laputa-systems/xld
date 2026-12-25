#!/bin/sh
# __start_NAME and __stop_NAME bound a section whose name is a C identifier.
. "$(dirname "$0")/common.inc"

cc a <<EOF
#include "sys.h"
extern const int __start_items[], __stop_items[];
__attribute__((section("items"), used)) static const int x = 3;
int main(void) { int sum = 0; for (const int *p = __start_items; p < __stop_items; p++) sum += *p; return sum; }
EOF
cc b <<EOF
__attribute__((section("items"), used)) static const int y = 20;
EOF
link -static -o out a.o b.o
run 23 ./out
