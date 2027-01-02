#include <errno.h>
#include <fcntl.h>
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int globals[4] = {3, 1, 4, 1};
static const char *names[] = {"alpha", "beta", "gamma"};
static __thread int tls_count = 7;
static jmp_buf jump;

static int add1(int value) { return value + 1; }

static int compare_ints(const void *left, const void *right) {
    int a = *(const int *)left;
    int b = *(const int *)right;
    return (a > b) - (a < b);
}

static void thrower(int value) { longjmp(jump, value); }

static void unused_function(int value) { (void)value; }

int main(int argc, char **argv) {
    if (argc != 3 || strcmp(argv[1], "alpha") != 0 || strcmp(argv[2], "beta") != 0) return 2;
    char line[64];
    if (fgets(line, (int)sizeof line, stdin) == NULL) return 3;
    line[strcspn(line, "\n")] = '\0';

    int *values = malloc(sizeof(int) * 5);
    if (values == NULL) return 4;
    for (int index = 0; index < 5; index++) values[index] = (index * 7 + 3) % 11;
    qsort(values, 5, sizeof(int), compare_ints);
    int sum = 0;
    for (int index = 0; index < 5; index++) sum += values[index];
    int *grown = realloc(values, sizeof(int) * 8);
    if (grown == NULL) return 5;
    memset(grown + 5, 0, sizeof(int) * 3);
    free(grown);

    int fd = open("probe.tmp", O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) return 6;
    if (write(fd, "crabc-file", 10) != 10) return 7;
    close(fd);
    char file_buffer[16];
    memset(file_buffer, 0, sizeof file_buffer);
    fd = open("probe.tmp", O_RDONLY);
    if (fd < 0) return 8;
    if (read(fd, file_buffer, 10) != 10) return 9;
    close(fd);
    unlink("probe.tmp");

    errno = 0;
    int missing = open("missing.tmp", O_RDONLY);
    int enoent = missing == -1 && errno == ENOENT;
    if (missing >= 0) close(missing);
    if (!enoent) return 10;

    int jumped = setjmp(jump);
    if (jumped == 0) thrower(9);
    tls_count += add1(4);

    char local[32];
    memset(local, 'x', sizeof local - 1);
    local[sizeof local - 1] = '\0';
    unused_function(globals[0]);
    printf("crabc-ok runtime argc=%d line=%s sum=%d tls=%d jump=%d file=%.10s enoent=%d names=%s%s glob=%d local=%c\n",
           argc, line, sum, tls_count, jumped, file_buffer, enoent,
           names[0], names[2], globals[1] + globals[2], local[0]);
    return 0;
}
