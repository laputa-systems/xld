#include <stdio.h>

int main(int argc, char **argv) {
    printf("crabc-ok hello argc=%d arg=%s\n", argc, argc > 1 ? argv[1] : "-");
    return 0;
}
