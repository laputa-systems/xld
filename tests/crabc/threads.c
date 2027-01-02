#include <pthread.h>
#include <stdio.h>
#include <string.h>

static __thread int local_value = 1;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static int total;

static void *worker(void *argument) {
    int id = *(int *)argument;
    local_value += id * 3;
    pthread_mutex_lock(&lock);
    total += local_value;
    pthread_mutex_unlock(&lock);
    return (void *)(long)(local_value + id);
}

int main(void) {
    pthread_t threads[4];
    int ids[4] = {1, 2, 3, 4};
    long results = 0;
    for (int index = 0; index < 4; index++) {
        if (pthread_create(&threads[index], NULL, worker, &ids[index]) != 0) return 2;
    }
    for (int index = 0; index < 4; index++) {
        void *ret = NULL;
        if (pthread_join(threads[index], &ret) != 0) return 3;
        results += (long)ret;
    }
    printf("crabc-ok threads total=%d results=%ld local=%d\n", total, results, local_value);
    return 0;
}
