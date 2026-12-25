#!/bin/sh
# Thread-local storage in a static program, across threads.
. "$(dirname "$0")/common.inc"

musl_cc a -pthread <<EOF
#include <pthread.h>
#include <stdio.h>
_Thread_local int set = 5; _Thread_local int zero; extern _Thread_local int other;
_Thread_local __attribute__((aligned(64))) int wide = 9;
static void *work(void *arg) { set += 1; zero += 2; other += 3; return (void *)(long)(set * 100 + zero * 10 + other + ((long)&wide % 64)); }
int main(void) {
  pthread_t thread; void *result; set = 50; other = 60;
  pthread_create(&thread, 0, work, 0); pthread_join(thread, &result);
  printf("%ld %d %d %d\n", (long)result, set, zero, other); return 41;
}
EOF
musl_cc b <<EOF
_Thread_local int other = 1;
EOF
link -static -o out "$SYSROOT/usr/lib/crt1.o" "$SYSROOT/usr/lib/crti.o" a.o b.o --start-group "$SYSROOT/usr/lib/libc.a" "$SYSROOT/gcc/libgcc.a" --end-group "$SYSROOT/usr/lib/crtn.o"
run 41 ./out
prints "624 50 0 60"
