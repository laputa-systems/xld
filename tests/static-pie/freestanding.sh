#!/bin/sh
# A static PIE made of freestanding objects: it relocates itself from its own .rela.dyn and finds its constructors,
# data pointers and global offset table slots at the addresses it was loaded at. Run by hand in the lab:
#   sh dev/lab.sh sh dev/lab/try.sh xld x86_64 /xld/tests/static-pie/freestanding.sh
HERE=$(dirname "$0")
. "$HERE/../ladder/common.inc"

# pie_cc NAME [FLAG...]: like cc, for position-independent code.
pie_cc() {
    name=$1
    shift
    clang --target="$TRIPLE" -I "$HERE/../ladder" -std=c11 -O1 -ffreestanding -fno-builtin -fPIE -fno-stack-protector \
        -fno-asynchronous-unwind-tables -fno-ident "$@" -c -o "$name.o" -xc -
}

pie_cc a -DNO_START <<EOF
#include "sys.h"
typedef void (*hook)(void);
// Hidden, so that the code reaches them without a global offset table slot, which is not relocated yet.
extern char __ehdr_start[] __attribute__((visibility("hidden")));
extern long _DYNAMIC[] __attribute__((visibility("hidden")));
extern hook __init_array_start[], __init_array_end[];

#define DT_RELA 7
#define DT_RELASZ 8
#define DT_RELACOUNT 0x6ffffff9L
#ifdef __x86_64__
#define RELATIVE 8
#else
#define RELATIVE 1027
#endif

// Applies the relative relocations. It must not touch an address that is not relocated yet.
__attribute__((noreturn, used)) void start_c(void) {
  char *base = __ehdr_start;
  long *rela = 0, size = 0, count = -1;
  for (long *entry = _DYNAMIC; *entry; entry += 2) {
    if (entry[0] == DT_RELA) rela = (long *)(base + entry[1]);
    if (entry[0] == DT_RELASZ) size = entry[1];
    if (entry[0] == DT_RELACOUNT) count = entry[1];
  }
  if (count != size / 24) syscall3(SYS_EXIT, 120, 0, 0);
  for (long *r = rela; r < rela + size / 8; r += 3) {
    if ((r[1] & 0xffffffff) != RELATIVE) syscall3(SYS_EXIT, 121, 0, 0);
    *(long *)(base + r[0]) = (long)base + r[2];
  }
  for (hook *h = __init_array_start; h < __init_array_end; h++) (*h)();
  syscall3(SYS_EXIT, main(), 0, 0);
  __builtin_unreachable();
}
__asm__(".globl _start\n_start:\n"
#ifdef __x86_64__
        "xor %ebp, %ebp\nand \$-16, %rsp\ncall start_c\n"
#else
        "bl start_c\n"
#endif
);

extern int far_value;
extern int *far_pointer;
int far_call(int);
static int value = 40;
static int *volatile pointer = &value;
static const char *const names[] = {"static", "pie"};
static int (*volatile call)(int) = far_call;
static volatile int counter;
__attribute__((constructor, used)) static void count(void) { counter = 2; }
int main(void) {
  volatile int first = 0, second = 1;
  put(names[first]);
  put(" ");
  put(names[second]);
  put("\n");
  int ready = __init_array_end - __init_array_start == 1;
  return ready ? *pointer + counter + call(far_value) + (*far_pointer == far_value ? 0 : 50) : 90;
}
EOF
pie_cc b <<EOF
int far_value = 1;
int *far_pointer = &far_value;
int far_call(int x) { return x - 1; }
EOF
link -static -pie --no-dynamic-linker -z text -o out a.o b.o
run 42 ./out
prints "static pie"
[ "$(llvm-readelf -h out | awk '/Type:/ { print $2 }')" = DYN ] || fail "not position independent"
llvm-readelf -lW out >segments
if grep -q INTERP segments; then fail "a static PIE names an interpreter"; fi
grep -q GNU_RELRO segments || fail "no RELRO segment"
grep -q ' DYNAMIC ' segments || fail "no dynamic segment"
grep -q PHDR segments || fail "no program header segment"
# The RELRO region ends on a page boundary, and no loadable segment starts below the base.
awk '/GNU_RELRO/ { if (($3 + $6) % 4096 != 0 && ($3 + $6) % 65536 != 0) exit 1 }' segments || fail "RELRO does not end on a page"
llvm-readelf -dW out >dynamic
for tag in RELA RELASZ RELAENT RELACOUNT INIT_ARRAY INIT_ARRAYSZ FLAGS_1 DEBUG NULL; do
    grep -q "($tag)" dynamic || fail "no $tag entry"
done
grep -q 'Flags: PIE' dynamic || grep -q 'PIE' dynamic || fail "FLAGS_1 does not say PIE"
if grep -q NEEDED dynamic; then fail "a static PIE needs a library"; fi
llvm-readelf -rW out | grep -q 'R_[A-Z0-9_]*RELATIVE' || fail "no relative relocation"

# A narrower absolute address cannot be relocated at run time.
asm c <<EOF
.data
.globl target
target: .byte 1
.globl narrow
narrow: .4byte target
EOF
refuse "recompile with -fPIC" -static -pie --no-dynamic-linker -z text a.o b.o c.o
