/* Decimal <-> IEEE binary32/binary64, using fixed-size stack storage.
   A binary64 rounding midpoint has at most 769 significant decimal digits
   ((2^54-1) * 5^1075). One sticky bit covers arbitrarily long input tails. */
#define FP_DIGITS 800
#define FP_BASE 1000000000u

typedef struct {
    unsigned char digits[FP_DIGITS];
    int used, exponent, sticky; /* exponent is the place of the first digit */
} FPDecimal;

typedef struct {
    int fraction_bits, bias;
    uint64_t infinity;
} FPFormat;

static const FPFormat binary32 = {23, 127, UINT64_C(0x7f800000)};
static const FPFormat binary64 = {52, 1023, UINT64_C(0x7ff0000000000000)};

static void fp_digit(FPDecimal *d, int digit) {
    if (d->used < FP_DIGITS) d->digits[d->used++] = (unsigned char)digit;
    else if (digit) d->sticky = 1;
}

static int fp_compare(const FPDecimal *a, const FPDecimal *b) {
    if (!a->used || !b->used) return (a->used != 0) - (b->used != 0);
    if (a->exponent != b->exponent) return a->exponent < b->exponent ? -1 : 1;
    int n = a->used > b->used ? a->used : b->used;
    for (int i = 0; i < n; i++) {
        int av = i < a->used ? a->digits[i] : 0;
        int bv = i < b->used ? b->digits[i] : 0;
        if (av != bv) return av < bv ? -1 : 1;
    }
    return a->sticky - b->sticky;
}

/* Expand m * 2^e exactly. For negative e use m * 5^(-e) * 10^e. */
static void fp_exact(FPDecimal *d, uint64_t m, int e) {
    uint32_t limbs[(FP_DIGITS + 8) / 9];
    int count = 0;
    d->used = d->sticky = d->exponent = 0;
    if (!m) return;
    while (m) {
        limbs[count++] = (uint32_t)(m % FP_BASE);
        m /= FP_BASE;
    }
    int remaining = e < 0 ? -e : e;
    while (remaining) {
        int step = e < 0 ? 12 : 29;
        if (step > remaining) step = remaining;
        uint32_t factor = 1;
        if (e >= 0) factor <<= step;
        else for (int i = 0; i < step; i++) factor *= 5;
        uint64_t carry = 0;
        for (int i = 0; i < count; i++) {
            uint64_t v = (uint64_t)limbs[i] * factor + carry;
            limbs[i] = (uint32_t)(v % FP_BASE);
            carry = v / FP_BASE;
        }
        if (carry) limbs[count++] = (uint32_t)carry;
        remaining -= step;
    }
    for (int i = count - 1; i >= 0; i--) {
        uint32_t v = limbs[i];
        for (uint32_t place = FP_BASE / 10; place; place /= 10) {
            int digit = (int)(v / place);
            if (digit || d->used) fp_digit(d, digit);
            v %= place;
        }
    }
    d->exponent = d->used - 1 + (e < 0 ? e : 0);
}

/* The successor of m * 2^e is (m+1) * 2^e, also at binade boundaries. */
static void fp_boundary(FPDecimal *d, const FPFormat *f, uint64_t bits, int midpoint) {
    uint64_t hidden = UINT64_C(1) << f->fraction_bits;
    int exponent = (int)(bits >> f->fraction_bits);
    uint64_t m = (bits & (hidden - 1)) + (exponent ? hidden : 0);
    int e = (exponent ? exponent : 1) - f->bias - f->fraction_bits;
    if (midpoint) { m = 2 * m + 1; e--; }
    fp_exact(d, m, e);
}

static uint64_t fp_round(const FPDecimal *d, const FPFormat *f) {
    if (!d->used || d->exponent < -324) return 0;
    if (d->exponent > 308) return f->infinity;
    uint64_t lo = 0, hi = f->infinity;
    FPDecimal candidate;
    while (hi - lo > 1) {
        uint64_t mid = lo + (hi - lo) / 2;
        fp_boundary(&candidate, f, mid, 0);
        int cmp = fp_compare(d, &candidate);
        if (cmp == 0) return mid;
        if (cmp > 0) lo = mid;
        else hi = mid;
    }
    fp_boundary(&candidate, f, lo, 1);
    int cmp = fp_compare(d, &candidate);
    return cmp > 0 || (cmp == 0 && (lo & 1)) ? hi : lo;
}

typedef struct {
    const char *text;
    int64_t len, pos;
    int from_stdin;
} FPSource;

static int fp_next(FPSource *s) {
    if (s->from_stdin) return next_char();
    return s->pos < s->len ? (unsigned char)s->text[s->pos++] : -1;
}

static int fp_end(FPSource *s, int c) {
    return c < 0 || (s->from_stdin && is_space_ch(c));
}

static int fp_parse(FPSource *s, const FPFormat *f, uint64_t *bits) {
    FPDecimal d;
    d.used = d.sticky = 0;
    int c = fp_next(s);
    if (s->from_stdin) while (is_space_ch(c)) c = fp_next(s);
    uint64_t sign = 0;
    if (c == '+' || c == '-') {
        if (c == '-') sign = f == &binary32 ? UINT64_C(1) << 31 : UINT64_C(1) << 63;
        c = fp_next(s);
    }
    if (c == 'I' || c == 'N') {
        int nan = c == 'N';
        const char *word = nan ? "NaN" : "Infinity";
        while (*word && c == *word) { word++; c = fp_next(s); }
        if (*word || !fp_end(s, c)) return 0;
        *bits = sign | f->infinity | (nan ? UINT64_C(1) << (f->fraction_bits - 1) : 0);
        return 1;
    }
    if (c < '0' || c > '9') return 0;
    int fractional = 0;
    int64_t place = 0;
    for (;;) {
        int digit = c - '0';
        if (fractional && !d.used) place--;
        if (!fractional && d.used) place++;
        if (d.used || digit) fp_digit(&d, digit);
        c = fp_next(s);
        if (!fractional && c == '.') {
            fractional = 1;
            c = fp_next(s);
            if (c < '0' || c > '9') return 0;
        }
        if (c < '0' || c > '9') break;
    }
    if (c == 'e' || c == 'E') {
        c = fp_next(s);
        int neg = c == '-';
        if (neg || c == '+') c = fp_next(s);
        if (c < '0' || c > '9') return 0;
        int64_t exponent = 0;
        do {
            if (exponent <= (INT64_MAX - 9) / 10) exponent = 10 * exponent + (c - '0');
            else exponent = INT64_MAX;
            c = fp_next(s);
        } while (c >= '0' && c <= '9');
        if (neg) place = place < INT64_MIN + exponent ? INT64_MIN : place - exponent;
        else place = place > INT64_MAX - exponent ? INT64_MAX : place + exponent;
    }
    if (!fp_end(s, c)) return 0;
    d.exponent = place > 1000 ? 1000 : place < -1000 ? -1000 : (int)place;
    *bits = sign | fp_round(&d, f);
    return 1;
}

/* All-ones is a NaN payload that the decimal grammar never produces. */
int64_t fast_rt_decimal_bits(int64_t width, const char *p, int64_t len) {
    FPSource src = {p, len, 0, 0};
    uint64_t bits;
    return fp_parse(&src, width == 32 ? &binary32 : &binary64, &bits) ? (int64_t)bits : -1;
}

/* A decimal rounds back to this float iff it lies between its two
   binary midpoints. Try the nearest decimal at each precision first. */
static void fp_shortest(FPDecimal *out, const FPFormat *f, uint64_t bits) {
    FPDecimal exact, low, high;
    fp_boundary(&exact, f, bits, 0);
    fp_boundary(&low, f, bits - 1, 1);
    fp_boundary(&high, f, bits, 1);
    const int inclusive = !(bits & 1);
    uint64_t prefix = 0;
    for (int n = 1; n <= (f == &binary32 ? 9 : 17); n++) {
        prefix = 10 * prefix + (n <= exact.used ? exact.digits[n - 1] : 0);
        int next = n < exact.used ? exact.digits[n] : 0;
        int round_up = next > 5;
        if (next == 5) {
            int k = n + 1;
            while (k < exact.used && exact.digits[k] == 0) k++;
            round_up = k < exact.used || (prefix & 1);
        }
        for (int attempt = 0; attempt < 2; attempt++) {
            uint64_t v = prefix + (attempt ? !round_up : round_up);
            fp_exact(out, v, 0);
            out->exponent += exact.exponent - n + 1;
            int l = fp_compare(out, &low), h = fp_compare(out, &high);
            if ((l > 0 || (l == 0 && inclusive)) && (h < 0 || (h == 0 && inclusive))) {
                while (out->used > 1 && out->digits[out->used - 1] == 0) out->used--;
                return;
            }
        }
    }
    fast_rt_panic("internal error formatting floating-point number");
}

static size_t fp_format(char *buf, const FPFormat *f, uint64_t bits) {
    uint64_t sign = f == &binary32 ? UINT64_C(1) << 31 : UINT64_C(1) << 63;
    size_t n = 0;
    int neg = (bits & sign) != 0;
    bits &= sign - 1;
    if (neg && bits <= f->infinity) buf[n++] = '-';
    if (bits == 0 || bits >= f->infinity) {
        const char *s = bits == 0 ? "0.0" : bits == f->infinity ? "Infinity" : "NaN";
        while (*s) buf[n++] = *s++;
        return n;
    }
    FPDecimal d;
    fp_shortest(&d, f, bits);
    int scientific = d.exponent < -4 || d.exponent >= 16;
    int point = scientific ? 1 : d.exponent + 1;
    if (point <= 0) buf[n++] = '0';
    for (int i = 0; i < point; i++) buf[n++] = i < d.used ? '0' + d.digits[i] : '0';
    buf[n++] = '.';
    for (int i = point; i < 0; i++) buf[n++] = '0';
    if (point >= d.used) buf[n++] = '0';
    for (int i = point > 0 ? point : 0; i < d.used; i++) buf[n++] = '0' + d.digits[i];
    if (scientific) {
        buf[n++] = 'e';
        n += format_int(d.exponent, buf + n);
    }
    return n;
}

typedef union { float value; uint32_t bits; } Float32;
typedef union { double value; uint64_t bits; } Float64;

static uint64_t fp_require(FPSource src, const FPFormat *f) {
    uint64_t bits;
    if (!fp_parse(&src, f, &bits)) fast_rt_panic("invalid floating-point input");
    return bits;
}

float fast_rt_f32_parse(const char *p, int64_t len) {
    Float32 v = {.bits = (uint32_t)fp_require((FPSource){p, len, 0, 0}, &binary32)};
    return v.value;
}

double fast_rt_f64_parse(const char *p, int64_t len) {
    Float64 v = {.bits = fp_require((FPSource){p, len, 0, 0}, &binary64)};
    return v.value;
}

float fast_rt_f32_read(void) {
    Float32 v = {.bits = (uint32_t)fp_require((FPSource){.from_stdin = 1}, &binary32)};
    return v.value;
}

double fast_rt_f64_read(void) {
    Float64 v = {.bits = fp_require((FPSource){.from_stdin = 1}, &binary64)};
    return v.value;
}

static void fp_print(const FPFormat *f, uint64_t bits) {
    char buf[64];
    size_t n = fp_format(buf, f, bits);
    buf[n++] = '\n';
    fd_write_buf(1, buf, n);
}

void fast_rt_f32_print(float x) { fp_print(&binary32, ((Float32){.value = x}).bits); }
void fast_rt_f64_print(double x) { fp_print(&binary64, ((Float64){.value = x}).bits); }

static void fp_show(FastStr *out, const FPFormat *f, uint64_t bits) {
    char buf[64];
    size_t n = fp_format(buf, f, bits);
    char *p = fast_rt_alloc((int64_t)n);
    copy_bytes(p, buf, n);
    out->ptr = p;
    out->len = (int64_t)n;
}

void fast_rt_f32_show(FastStr *out, float x) { fp_show(out, &binary32, ((Float32){.value = x}).bits); }
void fast_rt_f64_show(FastStr *out, double x) { fp_show(out, &binary64, ((Float64){.value = x}).bits); }

int64_t fast_rt_f64_truncate(double x) {
    if (!(x >= -0x1p63 && x < 0x1p63)) fast_rt_panic("floating-point value out of Int range");
    return (int64_t)x;
}

int64_t fast_rt_f32_truncate(float x) { return fast_rt_f64_truncate(x); }
