#!/bin/sh
# Constructor and destructor arrays, priorities, and their boundary symbols.
. "$(dirname "$0")/common.inc"

cc a <<EOF
#include "sys.h"
typedef void (*hook)(void);
extern hook __init_array_start[], __init_array_end[], __fini_array_start[], __fini_array_end[], __preinit_array_start[], __preinit_array_end[];
__attribute__((constructor)) static void last(void) { put("last "); }
__attribute__((constructor(200))) static void second(void) { put("second "); }
__attribute__((destructor)) static void done(void) { put("done\n"); }
int main(void) {
  for (hook *h = __init_array_start; h < __init_array_end; h++) (*h)();
  for (hook *h = __fini_array_end; h > __fini_array_start;) (*--h)();
  return __preinit_array_end - __preinit_array_start;
}
EOF
cc b <<EOF
#define NO_START
#include "sys.h"
__attribute__((constructor(101))) static void first(void) { put("first "); }
EOF
link -static -o out a.o b.o
run 0 ./out
prints "first second last done"
