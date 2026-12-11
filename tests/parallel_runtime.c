/* Native adversarial checks independent of FastHs code generation.
   Include the scheduler so the wraparound test can seed private cursors. */
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include "../rt/parallel.c"

_Noreturn void fast_rt_panic(const char *message) {
    fprintf(stderr, "%s\n", message);
    abort();
}

static _Atomic unsigned arrived;
static _Atomic unsigned hits[8192];

static void mark(const void *context, void *output, int64_t lo, int64_t hi) {
    int64_t n = *(const int64_t *)context;
    assert(0 <= lo && lo < hi && hi <= n);
    for (int64_t i = lo; i < hi; ++i) {
        assert(atomic_fetch_add(&hits[i], 1) == 0);
        ((int64_t *)output)[i] = n - i;
    }
}

/* Serial emulation, dropped participants or duplicate initial chunks
   cannot satisfy this barrier. The runner imposes a deadlock timeout. */
static void rendezvous(const void *context, void *output, int64_t lo, int64_t hi) {
    assert(hi == lo + 1);
    atomic_fetch_add(&arrived, 1);
    unsigned tries = 0;
    while (atomic_load(&arrived) < 4) backoff(&tries);
    mark(context, output, lo, hi);
}

static void transfer(const void *context, void *output, int64_t lo, int64_t hi) {
    (void)output;
    assert(hi == lo + 1);
    int64_t n = *(const int64_t *)context;
    if (lo == 0) {
        for (int64_t i = 0; i < n; ++i) assert(fast_rt_channel_send(i));
    } else {
        for (int64_t i = 0; i < n; ++i) {
            assert(fast_rt_channel_receive() == i);
            assert(fast_rt_channel_received());
        }
        assert(fast_rt_channel_receive() == 0 && !fast_rt_channel_received());
    }
}

int main(void) {
    static int64_t values[8192];
    int64_t n = 4;
    fast_rt_parallel(4, n, rendezvous, &n, values, 0);
    assert(atomic_load(&arrived) == 4);
    for (int i = 0; i < 4; ++i) assert(atomic_exchange(&hits[i], 0) == 1);
    for (int k = 0; k < 512; ++k) {
        n = (k * 3571) % 8192;
        fast_rt_parallel(1 + k % 8, n, mark, &n, values, 0);
        for (int64_t i = 0; i < n; ++i) {
            assert(atomic_exchange(&hits[i], 0) == 1);
            assert(values[i] == n - i);
        }
        if (k % 32 == 0) fast_rt_parallel(2, 2, transfer, &n, 0, 1);
    }
    /* Cross both the ring and 63-bit cursor boundary. */
    atomic_store(&channel.write, INDEX_MASK - 1);
    atomic_store(&channel.read, INDEX_MASK - 1);
    for (int i = 0; i < 5; ++i) {
        role = PRODUCER;
        assert(fast_rt_channel_send(i));
        role = CONSUMER;
        assert(fast_rt_channel_receive() == i && fast_rt_channel_received());
    }
    role = OUTSIDE;
    fast_rt_parallel_shutdown();
    puts("parallel runtime OK");
}
