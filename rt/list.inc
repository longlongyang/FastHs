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

static inline __attribute__((always_inline)) int64_t list_count(FastList xs, size_t stride) {
    if (__builtin_expect(xs.span != 0, 1)) {
        int64_t n = xs.span >> 1;
        return n < 0 ? -n : n;
    }
    int64_t linked = 0;
    while (xs.data && xs.span == 0) {
        linked++;
        xs = cons_tail(xs, stride);
    }
    int64_t n = xs.span >> 1;
    return linked + (n < 0 ? -n : n);
}

static inline __attribute__((always_inline)) char *list_storage(int64_t capacity, size_t stride) {
    if (__builtin_expect(capacity < 1 || capacity > INT64_MAX / 2, 0))
        fast_rt_panic("region capacity exceeded");
    size_t bytes;
    if (__builtin_expect((uint64_t)capacity <= 0x10000000ULL && stride <= 0x100000ULL, 1)) {
        bytes = sizeof(ListArray) + (size_t)capacity * stride;
    } else {
        if ((uint64_t)capacity > (INT64_MAX - sizeof(ListArray)) / stride)
            fast_rt_panic("region capacity exceeded");
        bytes = sizeof(ListArray) + (size_t)capacity * stride;
    }
    size_t req = (bytes + 7u) & ~(size_t)7u;
    unsigned char *p = fast_rt_cur_ptr;
    unsigned char *end = fast_rt_cur_end;
    ListArray *a;
    if (__builtin_expect((size_t)(end - p) >= req, 1)) {
        fast_rt_cur_ptr = p + req;
        a = (ListArray *)p;
    } else {
        a = (ListArray *)fast_rt_alloc((int64_t)bytes);
    }
    a->capacity = capacity;
    a->owner = fast_rt_region_depth;
    return (char *)(a + 1);
}

static inline __attribute__((always_inline)) void copy_list_8(int64_t *d, FastList xs) {
    if (__builtin_expect(xs.span > 0, 1)) {
        int64_t n = xs.span >> 1;
        const int64_t *s = (const int64_t *)xs.data;
        for (int64_t i = 0; i < n; i++) d[i] = s[i];
        return;
    }
    while (xs.data && xs.span == 0) {
        *d++ = *(const int64_t *)xs.data;
        xs = *(const FastList *)(xs.data + 8u);
    }
    int64_t n = xs.span >> 1;
    if (n > 0) {
        const int64_t *s = (const int64_t *)xs.data;
        for (int64_t i = 0; i < n; i++) d[i] = s[i];
    } else if (n < 0) {
        int64_t cnt = -n;
        const int64_t *s = (const int64_t *)xs.data;
        for (int64_t i = 0; i < cnt; i++) d[i] = s[-i];
    }
}

static inline __attribute__((always_inline)) void copy_list(char *dst, FastList xs, size_t stride) {
    if (stride == 8u) {
        copy_list_8((int64_t *)dst, xs);
        return;
    }
    if (__builtin_expect(xs.span > 0, 1)) {
        int64_t n = xs.span >> 1;
        copy_bytes(dst, xs.data, (size_t)n * stride);
        return;
    }
    while (xs.data && xs.span == 0) {
        copy_bytes(dst, xs.data, stride);
        dst += stride;
        xs = cons_tail(xs, stride);
    }
    int64_t n = xs.span >> 1;
    if (n > 0) {
        copy_bytes(dst, xs.data, (size_t)n * stride);
    } else if (n < 0) {
        int64_t cnt = -n;
        for (int64_t i = 0; i < cnt; i++) {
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
    int64_t n = xs.span >> 1;
    if (!n) {
        if (__builtin_expect(stride == 8, 1)) {
            n = list_count(xs, 8u);
            int64_t *d = (int64_t *)list_storage(n, 8u);
            copy_list_8(d, xs);
            ((ListArray *)d - 1)->used = n;
            *out = (FastList){(char *)(d + n - 1), -2 * n};
            return;
        }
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

static __attribute__((noinline, cold))
void fast_rt_list_append_slow(FastList *out, FastList a, FastList b, int64_t stride) {
    int64_t na = list_count(a, (size_t)stride);
    int64_t nb = list_count(b, (size_t)stride);
    if (na > INT64_MAX / 2 - nb) fast_rt_panic("region capacity exceeded");
    int64_t tot = na + nb;
    if (a.span & 1) {
        ListArray *hdr = (ListArray *)a.data - 1;
        if (hdr->owner == fast_rt_region_depth && hdr->used == na && nb <= hdr->capacity - na) {
            copy_list(a.data + (size_t)na * (size_t)stride, b, (size_t)stride);
            hdr->used = tot;
            *out = (FastList){a.data, 2 * tot + 1};
            return;
        }
    }
    int64_t cap = ((a.span & 1) && na < INT64_MAX / 4 && tot < na * 2) ? na * 2 : tot;
    char *data = list_storage(cap, (size_t)stride);
    copy_list(data, a, (size_t)stride);
    copy_list(data + (size_t)na * (size_t)stride, b, (size_t)stride);
    ((ListArray *)data - 1)->used = tot;
    *out = (FastList){data, 2 * tot + 1};
}

void fast_rt_list_append(FastList *out, const FastList *a_in, const FastList *b_in, int64_t stride) {
    FastList a = *a_in, b = *b_in;
    if (!a.data) { *out = b; return; }
    if (!b.data) { *out = a; return; }
    if (__builtin_expect(stride != 8, 0)) {
        fast_rt_list_append_slow(out, a, b, stride);
        return;
    }
    int64_t na = list_count(a, 8u);
    int64_t nb = list_count(b, 8u);
    if (__builtin_expect(na > INT64_MAX / 2 - nb, 0)) fast_rt_panic("region capacity exceeded");
    int64_t tot = na + nb;
    if (a.span & 1) {
        ListArray *hdr = (ListArray *)a.data - 1;
        if (hdr->owner == fast_rt_region_depth && hdr->used == na && nb <= hdr->capacity - na) {
            copy_list_8((int64_t *)a.data + na, b);
            hdr->used = tot;
            *out = (FastList){a.data, 2 * tot + 1};
            return;
        }
    }
    int64_t cap = ((a.span & 1) && na < INT64_MAX / 4 && tot < na * 2) ? na * 2 : tot;
    int64_t *d = (int64_t *)list_storage(cap, 8u);
    copy_list_8(d, a);
    copy_list_8(d + na, b);
    ((ListArray *)d - 1)->used = tot;
    *out = (FastList){(char *)d, 2 * tot + 1};
}

static __attribute__((noinline, cold))
void fast_rt_list_concat_n_slow(FastList *out, const FastList *parts, int64_t k, int64_t stride) {
    int64_t tot = 0;
    for (int64_t i = 0; i < k; i++) {
        if (!parts[i].data) continue;
        int64_t ni = list_count(parts[i], (size_t)stride);
        if (ni > INT64_MAX / 2 - tot) fast_rt_panic("region capacity exceeded");
        tot += ni;
    }
    if (tot == 0) { *out = (FastList){0, 0}; return; }
    char *data = list_storage(tot, (size_t)stride);
    char *cur = data;
    for (int64_t i = 0; i < k; i++) {
        if (!parts[i].data) continue;
        int64_t ni = list_count(parts[i], (size_t)stride);
        copy_list(cur, parts[i], (size_t)stride);
        cur += (size_t)ni * (size_t)stride;
    }
    ((ListArray *)data - 1)->used = tot;
    *out = (FastList){data, 2 * tot + 1};
}

void fast_rt_list_concat_n(FastList *out, const FastList *parts, int64_t k, int64_t stride) {
    if (__builtin_expect(stride != 8, 0)) {
        fast_rt_list_concat_n_slow(out, parts, k, stride);
        return;
    }
    int64_t tot = 0;
    for (int64_t i = 0; i < k; i++) {
        if (!parts[i].data) continue;
        int64_t ni = list_count(parts[i], 8u);
        if (__builtin_expect(ni > INT64_MAX / 2 - tot, 0)) fast_rt_panic("region capacity exceeded");
        tot += ni;
    }
    if (tot == 0) { *out = (FastList){0, 0}; return; }
    int64_t *d = (int64_t *)list_storage(tot, 8u);
    int64_t *cur = d;
    for (int64_t i = 0; i < k; i++) {
        if (!parts[i].data) continue;
        int64_t ni = list_count(parts[i], 8u);
        copy_list_8(cur, parts[i]);
        cur += ni;
    }
    ((ListArray *)d - 1)->used = tot;
    *out = (FastList){(char *)d, 2 * tot + 1};
}

void fast_rt_list_concat(FastList *out, const FastList *xss_in, int64_t stride) {
    FastList xss = *xss_in;
    if (!xss.data) {
        *out = (FastList){0, 0};
        return;
    }
    int64_t tot = 0;
    FastList it = xss;
    while (it.data && it.span == 0) {
        FastList sub = *(const FastList *)it.data;
        if (sub.data) {
            int64_t ni = list_count(sub, (size_t)stride);
            if (ni > INT64_MAX / 2 - tot) fast_rt_panic("region capacity exceeded");
            tot += ni;
        }
        it = cons_tail(it, sizeof(FastList));
    }
    int64_t n = it.span >> 1;
    if (n > 0) {
        const FastList *arr = (const FastList *)it.data;
        for (int64_t i = 0; i < n; i++) {
            if (!arr[i].data) continue;
            int64_t ni = list_count(arr[i], (size_t)stride);
            if (ni > INT64_MAX / 2 - tot) fast_rt_panic("region capacity exceeded");
            tot += ni;
        }
    } else if (n < 0) {
        const FastList *arr = (const FastList *)it.data;
        int64_t cnt = -n;
        for (int64_t i = 0; i < cnt; i++) {
            FastList sub = arr[-i];
            if (!sub.data) continue;
            int64_t ni = list_count(sub, (size_t)stride);
            if (ni > INT64_MAX / 2 - tot) fast_rt_panic("region capacity exceeded");
            tot += ni;
        }
    }
    if (tot == 0) {
        *out = (FastList){0, 0};
        return;
    }
    char *data = list_storage(tot, (size_t)stride);
    char *cur = data;
    it = xss;
    while (it.data && it.span == 0) {
        FastList sub = *(const FastList *)it.data;
        if (sub.data) {
            int64_t ni = list_count(sub, (size_t)stride);
            copy_list(cur, sub, (size_t)stride);
            cur += (size_t)ni * (size_t)stride;
        }
        it = cons_tail(it, sizeof(FastList));
    }
    n = it.span >> 1;
    if (n > 0) {
        const FastList *arr = (const FastList *)it.data;
        for (int64_t i = 0; i < n; i++) {
            if (!arr[i].data) continue;
            int64_t ni = list_count(arr[i], (size_t)stride);
            copy_list(cur, arr[i], (size_t)stride);
            cur += (size_t)ni * (size_t)stride;
        }
    } else if (n < 0) {
        const FastList *arr = (const FastList *)it.data;
        int64_t cnt = -n;
        for (int64_t i = 0; i < cnt; i++) {
            FastList sub = arr[-i];
            if (!sub.data) continue;
            int64_t ni = list_count(sub, (size_t)stride);
            copy_list(cur, sub, (size_t)stride);
            cur += (size_t)ni * (size_t)stride;
        }
    }
    ((ListArray *)data - 1)->used = tot;
    *out = (FastList){data, 2 * tot + 1};
}

void fast_rt_list_alloc(FastList *out, int64_t n, int64_t stride) {
    if (n <= 0) {
        *out = (FastList){0, 0};
        return;
    }
    char *data = list_storage(n, (size_t)stride);
    ((ListArray *)data - 1)->used = n;
    *out = (FastList){data, 2 * n + 1};
}

static inline int64_t utf8_decode_step(const unsigned char *p, int64_t len, int64_t *idx) {
    int64_t i = *idx;
    unsigned char b0 = p[i];
    if (b0 < 0x80u) { *idx = i + 1; return (int64_t)b0; }
    if ((b0 & 0xE0u) == 0xC0u && i + 1 < len && (p[i + 1] & 0xC0u) == 0x80u) {
        int64_t cp = ((int64_t)(b0 & 0x1Fu) << 6) | (int64_t)(p[i + 1] & 0x3Fu);
        if (cp >= 0x80) { *idx = i + 2; return cp; }
    } else if ((b0 & 0xF0u) == 0xE0u && i + 2 < len &&
               (p[i + 1] & 0xC0u) == 0x80u && (p[i + 2] & 0xC0u) == 0x80u) {
        int64_t cp = ((int64_t)(b0 & 0x0Fu) << 12) | ((int64_t)(p[i + 1] & 0x3Fu) << 6) |
                     (int64_t)(p[i + 2] & 0x3Fu);
        if (cp >= 0x800) { *idx = i + 3; return cp; }
    } else if ((b0 & 0xF8u) == 0xF0u && i + 3 < len &&
               (p[i + 1] & 0xC0u) == 0x80u && (p[i + 2] & 0xC0u) == 0x80u &&
               (p[i + 3] & 0xC0u) == 0x80u) {
        int64_t cp = ((int64_t)(b0 & 0x07u) << 18) | ((int64_t)(p[i + 1] & 0x3Fu) << 12) |
                     ((int64_t)(p[i + 2] & 0x3Fu) << 6) | (int64_t)(p[i + 3] & 0x3Fu);
        if (cp >= 0x10000 && cp <= 0x10FFFF) { *idx = i + 4; return cp; }
    }
    *idx = i + 1;
    return (int64_t)b0;
}

static inline int64_t utf8_char_len(int64_t c) {
    uint64_t u = (uint64_t)c;
    if (u < 0x80u) return 1;
    if (u < 0x800u) return 2;
    if (u < 0x10000u) return 3;
    if (u <= 0x10FFFFu) return 4;
    return 3;
}

static inline int64_t utf8_encode_cp(char *dst, int64_t c) {
    uint64_t u = (uint64_t)c;
    if (__builtin_expect(u < 0x80u, 1)) {
        dst[0] = (char)u;
        return 1;
    }
    if (u < 0x800u) {
        dst[0] = (char)(0xC0u | (u >> 6));
        dst[1] = (char)(0x80u | (u & 0x3Fu));
        return 2;
    }
    if (u < 0x10000u) {
        dst[0] = (char)(0xE0u | (u >> 12));
        dst[1] = (char)(0x80u | ((u >> 6) & 0x3Fu));
        dst[2] = (char)(0x80u | (u & 0x3Fu));
        return 3;
    }
    if (u <= 0x10FFFFu) {
        dst[0] = (char)(0xF0u | (u >> 18));
        dst[1] = (char)(0x80u | ((u >> 12) & 0x3Fu));
        dst[2] = (char)(0x80u | ((u >> 6) & 0x3Fu));
        dst[3] = (char)(0x80u | (u & 0x3Fu));
        return 4;
    }
    dst[0] = (char)0xEF; dst[1] = (char)0xBF; dst[2] = (char)0xBD;
    return 3;
}

void fast_rt_str_to_chars(FastList *out, const char *p, int64_t len) {
    if (len <= 0) {
        *out = (FastList){0, 0};
        return;
    }
    char *data = list_storage(len, 8u);
    int64_t *dst = (int64_t *)data;
    const unsigned char *up = (const unsigned char *)p;
    int64_t cnt = 0;
    int64_t i = 0;
    while (i + 8 <= len) {
        uint64_t w = ((const FastU64U *)(up + i))->v;
        if (__builtin_expect((w & 0x8080808080808080ULL) == 0, 1)) {
            dst[cnt]     = (int64_t)up[i];
            dst[cnt + 1] = (int64_t)up[i + 1];
            dst[cnt + 2] = (int64_t)up[i + 2];
            dst[cnt + 3] = (int64_t)up[i + 3];
            dst[cnt + 4] = (int64_t)up[i + 4];
            dst[cnt + 5] = (int64_t)up[i + 5];
            dst[cnt + 6] = (int64_t)up[i + 6];
            dst[cnt + 7] = (int64_t)up[i + 7];
            cnt += 8;
            i += 8;
        } else {
            break;
        }
    }
    while (i < len) {
        unsigned char b = up[i];
        if (__builtin_expect(b < 0x80u, 1)) {
            dst[cnt++] = (int64_t)b;
            i++;
        } else {
            dst[cnt++] = utf8_decode_step(up, len, &i);
        }
    }
    ((ListArray *)data - 1)->used = cnt;
    *out = (FastList){data, 2 * cnt + 1};
}

void fast_rt_str_from_chars(FastStr *out, const FastList *input) {
    FastList xs = *input;
    if (!xs.data) {
        out->ptr = "";
        out->len = 0;
        return;
    }
    int64_t bytes = 0;
    int non_ascii = 0;
    FastList cur = xs;
    while (cur.data && cur.span == 0) {
        int64_t cp = *(const int64_t *)cur.data;
        if (__builtin_expect((uint64_t)cp >= 0x80u, 0)) { non_ascii = 1; bytes += utf8_char_len(cp); }
        else bytes++;
        cur = cons_tail(cur, 8u);
    }
    int64_t k = cur.span / 2;
    if (k > 0) {
        const int64_t *src = (const int64_t *)cur.data;
        for (int64_t i = 0; i < k; i++) {
            int64_t cp = src[i];
            if (__builtin_expect((uint64_t)cp >= 0x80u, 0)) { non_ascii = 1; bytes += utf8_char_len(cp); }
            else bytes++;
        }
    } else if (k < 0) {
        const int64_t *src = (const int64_t *)cur.data;
        int64_t cnt = -k;
        for (int64_t i = 0; i < cnt; i++) {
            int64_t cp = src[-i];
            if (__builtin_expect((uint64_t)cp >= 0x80u, 0)) { non_ascii = 1; bytes += utf8_char_len(cp); }
            else bytes++;
        }
    }
    char *buf = (char *)fast_alloc_inline(bytes);
    int64_t idx = 0;
    if (__builtin_expect(!non_ascii, 1)) {
        while (xs.data && xs.span == 0) {
            buf[idx++] = (char)(*(const int64_t *)xs.data);
            xs = cons_tail(xs, 8u);
        }
        if (k > 0) {
            const int64_t *src = (const int64_t *)xs.data;
            for (int64_t i = 0; i < k; i++) buf[idx + i] = (char)src[i];
        } else if (k < 0) {
            const int64_t *src = (const int64_t *)xs.data;
            int64_t cnt = -k;
            for (int64_t i = 0; i < cnt; i++) buf[idx + i] = (char)src[-i];
        }
    } else {
        while (xs.data && xs.span == 0) {
            idx += utf8_encode_cp(buf + idx, *(const int64_t *)xs.data);
            xs = cons_tail(xs, 8u);
        }
        if (k > 0) {
            const int64_t *src = (const int64_t *)xs.data;
            for (int64_t i = 0; i < k; i++) idx += utf8_encode_cp(buf + idx, src[i]);
        } else if (k < 0) {
            const int64_t *src = (const int64_t *)xs.data;
            int64_t cnt = -k;
            for (int64_t i = 0; i < cnt; i++) idx += utf8_encode_cp(buf + idx, src[-i]);
        }
    }
    out->ptr = buf;
    out->len = bytes;
}
