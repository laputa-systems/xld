// Freestanding start-up and system calls for ladder rungs.
typedef unsigned long size_t;
int main(void);

static long syscall3(long number, long a, long b, long c) {
#ifdef __x86_64__
  long result;
  __asm__ volatile("syscall" : "=a"(result) : "a"(number), "D"(a), "S"(b), "d"(c) : "rcx", "r11", "memory");
  return result;
#else
  register long x8 __asm__("x8") = number;
  register long x0 __asm__("x0") = a;
  register long x1 __asm__("x1") = b;
  register long x2 __asm__("x2") = c;
  __asm__ volatile("svc 0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2) : "memory");
  return x0;
#endif
}

#ifdef __x86_64__
#define SYS_WRITE 1
#define SYS_EXIT 60
#else
#define SYS_WRITE 64
#define SYS_EXIT 93
#endif

__attribute__((unused)) static void put(const char *text) {
  size_t length = 0;
  while (text[length]) length++;
  syscall3(SYS_WRITE, 1, (long)text, (long)length);
}

#ifndef NO_START
__attribute__((noreturn, used)) void start_c(void) {
  syscall3(SYS_EXIT, main(), 0, 0);
  __builtin_unreachable();
}
__asm__(".globl _start\n_start:\n"
#ifdef __x86_64__
        "xor %ebp, %ebp\nand $-16, %rsp\ncall start_c\n"
#else
        "bl start_c\n"
#endif
);
#endif
