#include <stdint.h>
#include <unistd.h>

#define OUT_BUF_SIZE 8192
#define IN_BUF_SIZE  4096

static char out_buf[OUT_BUF_SIZE];
static size_t out_pos = 0;

static char in_buf[IN_BUF_SIZE];
static size_t in_pos = 0;
static size_t in_len = 0;

static void write_all(int fd, const char *p, size_t n) {
    size_t off = 0;
    while (off < n) {
        ssize_t r = write(fd, p + off, n - off);
        if (r <= 0) {
            break;
        }
        off += (size_t)r;
    }
}

void fast_rt_flush(void) {
    if (out_pos > 0) {
        write_all(1, out_buf, out_pos);
        out_pos = 0;
    }
}

__attribute__((noreturn))
void fast_rt_panic(const char *msg) {
    fast_rt_flush();
    size_t len = 0;
    while (msg[len] != '\0') {
        len++;
    }
    write_all(2, msg, len);
    write_all(2, "\n", 1);
    _exit(1);
}

void fast_rt_print_int(int64_t x) {
    char tmp[32];
    size_t len = 0;
    int neg = 0;
    uint64_t u;
    if (x < 0) {
        neg = 1;
        u = (uint64_t)(-(x + 1)) + 1ULL;
    } else {
        u = (uint64_t)x;
    }
    if (u == 0) {
        tmp[len++] = '0';
    } else {
        while (u > 0) {
            tmp[len++] = (char)('0' + (u % 10ULL));
            u /= 10ULL;
        }
    }
    if (neg) {
        tmp[len++] = '-';
    }
    if (out_pos + len + 1 > OUT_BUF_SIZE) {
        fast_rt_flush();
    }
    for (size_t i = 0; i < len; i++) {
        out_buf[out_pos++] = tmp[len - 1 - i];
    }
    out_buf[out_pos++] = '\n';
}

static int next_char(void) {
    if (in_pos >= in_len) {
        ssize_t r = read(0, in_buf, IN_BUF_SIZE);
        if (r <= 0) {
            return -1;
        }
        in_pos = 0;
        in_len = (size_t)r;
    }
    return (unsigned char)in_buf[in_pos++];
}

static int is_space(int c) {
    return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\v' || c == '\f';
}

int64_t fast_rt_read_int(void) {
    int c = next_char();
    while (c != -1 && is_space(c)) {
        c = next_char();
    }
    int neg = 0;
    if (c == '-') {
        neg = 1;
        c = next_char();
    } else if (c == '+') {
        c = next_char();
    }
    uint64_t acc = 0;
    int digits = 0;
    while (c >= '0' && c <= '9') {
        acc = acc * 10ULL + (uint64_t)(c - '0');
        digits = 1;
        c = next_char();
    }
    if (!digits) {
        fast_rt_panic("readInt: no integer on stdin");
    }
    if (c != -1 && in_pos > 0) {
        in_pos--;
    }
    if (neg) {
        return (int64_t)(0ULL - acc);
    }
    return (int64_t)acc;
}
