#!/bin/sh
# Thread-local storage in a static program that sets the thread pointer itself, without a libc. Run in the lab:
#   sh dev/lab.sh sh dev/lab/try.sh xld x86_64 tests/tls/freestanding.sh
# The program builds the initial block from the PT_TLS segment, as a C library does, and reads and writes the variables
# through each access model. A model is built with its own compiler flags and linked with the same linker.
. /xld/tests/ladder/common.inc
LADDER=/xld/tests/ladder

program() {
    cat <<'C'
#include "sys.h"
#define NO_BLOCK 0
typedef unsigned long u64;
__thread int plain = 7;
__thread int zero;
__thread char big[300] = {1, 2, 3};
__thread __attribute__((aligned(64))) long wide = 9;
__thread int tail;
extern __thread int other;
extern __thread int others[4];
static char block[8192] __attribute__((aligned(4096)));
extern char __ehdr_start[];

static u64 word(const char *at) { return *(const u64 *)at; }
static u64 up(u64 value, u64 align) { return (value + align - 1) / align * align; }

static void install(void) {
  const char *header = __ehdr_start;
  u64 table = word(header + 32);
  unsigned count = *(const unsigned short *)(header + 56);
  for (unsigned index = 0; index < count; index++) {
    const char *entry = header + table + index * 56;
    if (*(const unsigned *)entry != 7) continue;
    u64 address = word(entry + 16), filesz = word(entry + 32), memsz = word(entry + 40), align = word(entry + 48);
    char *source = (char *)address;
#ifdef __x86_64__
    char *base = block;
    char *tp = base + up(memsz, align);
    for (u64 at = 0; at < filesz; at++) base[at] = source[at];
    *(char **)tp = tp;
    syscall3(158, 0x1002, (long)tp, 0);
#else
    char *tp = block;
    char *base = tp + up(16, align);
    for (u64 at = 0; at < filesz; at++) base[at] = source[at];
    __asm__ volatile("msr tpidr_el0, %0" : : "r"(tp));
#endif
    return;
  }
  put("no PT_TLS\n");
  syscall3(SYS_EXIT, 90, 0, 0);
}

static void number(long value) {
  char text[24]; int at = 23; text[at] = 0;
  if (value == 0) text[--at] = '0';
  int negative = value < 0; if (negative) value = -value;
  while (value) { text[--at] = '0' + value % 10; value /= 10; }
  if (negative) text[--at] = '-';
  put(text + at); put(" ");
}

int main(void) {
  install();
  plain += 1; zero += 2; other += 3; big[299] = 4; wide += 1; tail = 5; others[2] = 6;
  number(plain); number(zero); number(other); number(big[0] + big[2] + big[299]); number(wide); number(tail); number(others[2]); number(others[0]);
  number((long)&wide % 64);
  put("\n");
  return plain + zero + other == 8 + 2 + 4 ? 41 : 1;
}
C
}
program >main.c
cat >other.c <<'C'
__thread int other = 1;
__thread int others[4] = {1, 2, 3, 4};
C
# The access models each processor's compiler can emit and xld rewrites. General dynamic and local dynamic of arm64's
# traditional dialect (TLSGD, TLSLD) are refused by name until implemented.
case "$MACHINE" in
    x86_64) set -- "-fno-pic" "-fno-pic -ftls-model=initial-exec" "-fpic -ftls-model=global-dynamic" "-fpic -ftls-model=local-dynamic" "-fpic -ftls-model=global-dynamic -mtls-dialect=gnu2" ;;
    *) set -- "-fno-pic" "-fno-pic -ftls-model=initial-exec" "-fpic -ftls-model=global-dynamic" ;;
esac
for flags in "$@"; do
    # shellcheck disable=SC2086
    clang --target="$TRIPLE" -I "$LADDER" -std=gnu11 -O1 -ffreestanding -fno-builtin -fno-stack-protector -fno-asynchronous-unwind-tables -fno-ident $flags -c -o main.o main.c
    # shellcheck disable=SC2086
    clang --target="$TRIPLE" -std=gnu11 -O1 -ffreestanding -fno-builtin -fno-stack-protector -fno-asynchronous-unwind-tables -fno-ident $flags -c -o other.o other.c
    link -static -o out main.o other.o
    status=0
    $EXEC ./out >run.out || status=$?
    echo "[$flags] status $status: $(cat run.out)"
    [ "$status" -eq 41 ] || fail "[$flags] exited $status"
    [ "$(cat run.out)" = "8 2 4 8 10 5 6 1 0 " ] || fail "[$flags] printed '$(cat run.out)'"
done
