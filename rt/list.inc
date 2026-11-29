/* Keep the C and LLVM views in rt/list.ll identical. data always addresses
   the logical head. A zero span denotes nil (NULL) or { element, tail }. */
typedef struct {
    char *data;
    int64_t span;
} FastList;

typedef struct {
    int64_t used, capacity, owner;
} ListArray;

static FastList cons_tail(FastList xs, size_t stride) {
    size_t offset = (stride + 7u) & ~(size_t)7u;
    return *(const FastList *)(xs.data + offset);
}

static int64_t list_count(FastList xs, size_t stride) {
    int64_t linked = 0;
    while (xs.data && xs.span == 0) {
        linked++;
        xs = cons_tail(xs, stride);
    }
    int64_t n = xs.span / 2;
    return linked + (n < 0 ? -n : n);
}

static char *list_storage(int64_t capacity, size_t stride) {
    if (capacity < 1 || capacity > INT64_MAX / 2 ||
        (uint64_t)capacity > (INT64_MAX - sizeof(ListArray)) / stride)
        fast_rt_panic("region capacity exceeded");
    ListArray *a = fast_rt_alloc((int64_t)(sizeof(ListArray) + (size_t)capacity * stride));
    a->capacity = capacity;
    a->owner = fast_rt_region_depth;
    return (char *)(a + 1);
}

static void copy_list(char *dst, FastList xs, size_t stride) {
    while (xs.data && xs.span == 0) {
        copy_bytes(dst, xs.data, stride);
        dst += stride;
        xs = cons_tail(xs, stride);
    }
    int64_t n = xs.span / 2;
    if (n > 0) {
        copy_bytes(dst, xs.data, (size_t)n * stride);
    } else {
        for (int64_t i = 0; i < -n; i++) {
            copy_bytes(dst, xs.data - (size_t)i * stride, stride);
            dst += stride;
        }
    }
}

/* Full arrays double. A branch, slice or outer-region input detaches its
   live values. The caller writes the new element into the returned slot. */
void *fast_rt_list_grow(FastList *out, const FastList *input, int64_t stride, int64_t hint) {
    FastList xs = *input;
    int64_t n = list_count(xs, (size_t)stride);
    if (n > INT64_MAX / 2) fast_rt_panic("region capacity exceeded");
    int64_t cap = n ? n * 2 : (hint > 0 ? hint : 1);
    char *data = list_storage(cap, (size_t)stride);
    copy_list(data, xs, (size_t)stride);
    ((ListArray *)data - 1)->used = n + 1;
    *out = (FastList){data, 2 * (n + 1) + 1};
    return data + (size_t)n * stride;
}

void fast_rt_list_reverse(FastList *out, const FastList *input, int64_t stride) {
    FastList xs = *input;
    if (!xs.data) {
        *out = xs;
        return;
    }
    int64_t n = xs.span / 2;
    if (!n) {
        n = list_count(xs, (size_t)stride);
        char *data = list_storage(n, (size_t)stride);
        copy_list(data, xs, (size_t)stride);
        ((ListArray *)data - 1)->used = n;
        xs.data = data;
    }
    char *last = n > 0 ? xs.data + (size_t)(n - 1) * stride
                       : xs.data - (size_t)(-n - 1) * stride;
    *out = (FastList){last, -2 * n};
}
