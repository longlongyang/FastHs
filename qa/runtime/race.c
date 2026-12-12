/* Positive control for TSan only. Neither write happens-before the other,
   even when both threads are scheduled on a single CPU. */
#include <pthread.h>

static volatile int shared;
static void *writer(void *unused) {
    (void)unused;
    shared = 1;
    return 0;
}

int main(void) {
    pthread_t thread;
    if (pthread_create(&thread, 0, writer, 0)) return 3;
    shared = 2;
    return pthread_join(thread, 0) ? 4 : 0;
}
