#include <stdio.h>
#include <stdlib.h>

__attribute__((constructor(101))) static void ctor_early(void) { printf("ctor101 "); }
__attribute__((constructor(102))) static void ctor_late(void) { printf("ctor102 "); }
__attribute__((destructor)) static void dtor(void) { printf("dtor\n"); }
static void bye(void) { printf("atexit "); }

int main(void) {
    atexit(bye);
    printf("main ");
    return 0;
}
