#include <stdio.h>

int from_a(int value);
const char *from_b(void);
long bump(long value);

int main(void) {
    printf("crabc-ok multi a=%d b=%s tls=%ld\n", from_a(5), from_b(), bump(7));
    return 0;
}
