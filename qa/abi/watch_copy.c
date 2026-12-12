/* Test-only adapter around the real copy helper. Check the requested extent
   before any memory access, including the deliberately failing control. */
#define fast_rt_copy_mem original_copy_mem
#include "original_fastrt.c"
#undef fast_rt_copy_mem

static int64_t expected_src;
static int64_t expected_size;
static int64_t observations;

void abi_expect_copy(void *src, int64_t n) {
    if (expected_src || !src) fast_rt_panic("invalid copy expectation");
    expected_src = (int64_t)(uintptr_t)src;
    expected_size = n;
}

void fast_rt_copy_mem(int64_t dst, int64_t src, int64_t n) {
    if (expected_src) {
        if (expected_src != src || expected_size != n)
            fast_rt_panic("unexpected copy extent");
        expected_src = 0;
        ++observations;
    }
    original_copy_mem(dst, src, n);
}

int64_t abi_copy_observations(void) {
    return expected_src ? -1 : observations;
}
