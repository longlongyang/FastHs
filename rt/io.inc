/* Extended Haskell 2010 Handle I/O, structured IOError state, errno, and FFI raw memory ops.
   Uses ONLY existing allowlisted OS syscalls (open/read/write/close/lseek/errno), zero malloc. */

static int64_t io_try_depth = 0;
int8_t         fast_rt_io_err_flag = 0;
static int64_t io_err_kind = 0;
static int64_t io_err_handle = -1;
static char    io_err_loc[128];
static int64_t io_err_loc_len = 0;
static char    io_err_msg[512];
static int64_t io_err_msg_len = 0;
static char    io_err_file[512];
static int64_t io_err_file_len = 0;

static FdSlot *find_slot(int fd) {
    for (int i = 0; i < MAX_FD_SLOTS; i++) {
        if (fd_slots[i].used && fd_slots[i].fd == fd) return &fd_slots[i];
    }
    return 0;
}

static int read_raw_byte(int fd) {
    if (fd == 0) {
        return next_char();
    }
    FdSlot *s = find_slot(fd);
    if (s && s->unget_ch >= 0) {
        int ch = s->unget_ch;
        s->unget_ch = -1;
        return ch;
    }
    if (s && s->pos > 0) {
        flush_slot(s);
    }
    unsigned char b = 0;
    int64_t r;
    do {
        r = os_read(fd, (char *)&b, 1);
    } while (r < 0 && errno == EINTR);
    if (r <= 0) {
        if (s && r == 0) s->eof_flag = 1;
        return r == 0 ? -1 : -2;
    }
    if (s) s->eof_flag = 0;
    return (int)b;
}

static void unget_raw_byte(int fd, int b) {
    if (b < 0) return;
    if (fd == 0) {
        if (in_pos > 0) {
            in_pos--;
            in_buf[in_pos] = (char)b;
        }
        return;
    }
    FdSlot *s = find_or_alloc_slot(fd);
    if (s) {
        s->unget_ch = b;
        s->eof_flag = 0;
    }
}

int64_t fast_rt_open_mode(const char *p, int64_t len, int64_t mode) {
    const PathChar *path = copy_path(p, len);
    int fd = os_open_mode(path, (int)mode);
    if (fd < 0) return -1;
    FdSlot *s = find_or_alloc_slot(fd);
    if (!s) {
        os_close(fd);
        errno = EMFILE;
        return -1;
    }
    s->mode = (int)mode;
    s->buf_mode = 2; /* BlockBuffering */
    s->buf_size = 0;
    s->unget_ch = -1;
    s->eof_flag = 0;
    return (int64_t)fd;
}

void fast_rt_h_flush(int64_t fd64) {
    FdSlot *s = find_slot((int)fd64);
    if (s) flush_slot(s);
}

int64_t fast_rt_h_get_char(int64_t fd64) {
    int fd = (int)fd64;
    int b0 = read_raw_byte(fd);
    if (b0 < 0) return (int64_t)b0;
    if (b0 < 0x80) return (int64_t)b0;
    if ((b0 & 0xE0) == 0xC0) {
        int b1 = read_raw_byte(fd);
        if (b1 < 0) return (int64_t)b0;
        return (int64_t)(((b0 & 0x1F) << 6) | (b1 & 0x3F));
    }
    if ((b0 & 0xF0) == 0xE0) {
        int b1 = read_raw_byte(fd);
        int b2 = read_raw_byte(fd);
        if (b1 < 0 || b2 < 0) return (int64_t)b0;
        return (int64_t)(((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F));
    }
    if ((b0 & 0xF8) == 0xF0) {
        int b1 = read_raw_byte(fd);
        int b2 = read_raw_byte(fd);
        int b3 = read_raw_byte(fd);
        if (b1 < 0 || b2 < 0 || b3 < 0) return (int64_t)b0;
        return (int64_t)(((b0 & 0x07) << 18) | ((b1 & 0x3F) << 12) | ((b2 & 0x3F) << 6) | (b3 & 0x3F));
    }
    return (int64_t)b0;
}

int64_t fast_rt_h_lookahead(int64_t fd64) {
    int fd = (int)fd64;
    int b = read_raw_byte(fd);
    if (b >= 0) unget_raw_byte(fd, b);
    return (int64_t)b;
}

int8_t fast_rt_h_is_eof(int64_t fd64) {
    int fd = (int)fd64;
    FdSlot *s = find_slot(fd);
    if (s && s->eof_flag) return 1;
    int b = read_raw_byte(fd);
    if (b == -1) return 1;
    if (b >= 0) unget_raw_byte(fd, b);
    return 0;
}

static char *grow_buffer(char *buf, int64_t len, int64_t *capacity) {
    if (*capacity <= 0 || *capacity > INT64_MAX / 2 || len < 0 || len > *capacity)
        fast_rt_panic("input buffer capacity exceeded");
    *capacity *= 2;
    char *next = (char *)fast_rt_alloc(*capacity);
    copy_bytes(next, buf, (size_t)len);
    return next;
}

void fast_rt_h_get_line(FastStr *out, int64_t fd64) {
    int fd = (int)fd64;
    int64_t cap = 128;
    int64_t len = 0;
    char *buf = (char *)fast_rt_alloc(cap);
    while (1) {
        int b = read_raw_byte(fd);
        if (b < 0) {
            if (len == 0) {
                out->ptr = "";
                out->len = -1; /* EOF sentinel */
                return;
            }
            break;
        }
        if (b == '\n') break;
        if (len >= cap) {
            buf = grow_buffer(buf, len, &cap);
        }
        buf[len++] = (char)b;
    }
    if (len > 0 && buf[len - 1] == '\r') len--;
    out->ptr = buf;
    out->len = len;
}

void fast_rt_h_get_contents(FastStr *out, int64_t fd64) {
    int fd = (int)fd64;
    int64_t cap = 4096;
    int64_t len = 0;
    char *buf = (char *)fast_rt_alloc(cap);
    /* Drain buffered/pushed-back bytes first */
    if (fd == 0) {
        while (in_pos < in_len) {
            if (len >= cap) {
                buf = grow_buffer(buf, len, &cap);
            }
            buf[len++] = in_buf[in_pos++];
        }
    } else {
        FdSlot *s = find_slot(fd);
        if (s && s->pos > 0) flush_slot(s);
        if (s && s->unget_ch >= 0) {
            buf[len++] = (char)s->unget_ch;
            s->unget_ch = -1;
        }
    }
    while (1) {
        if (len >= cap) {
            buf = grow_buffer(buf, len, &cap);
        }
        int64_t r;
        do {
            r = os_read(fd, buf + len, (size_t)(cap - len));
        } while (r < 0 && errno == EINTR);
        if (r <= 0) {
            FdSlot *s = find_slot(fd);
            if (s && r == 0) s->eof_flag = 1;
            break;
        }
        len += r;
    }
    out->ptr = buf;
    out->len = len;
}

int64_t fast_rt_h_seek(int64_t fd64, int64_t whence, int64_t off) {
    int fd = (int)fd64;
    FdSlot *s = find_slot(fd);
    if (s) {
        flush_slot(s);
        s->unget_ch = -1;
        s->eof_flag = 0;
    }
    int w = (whence == 0) ? SEEK_SET : ((whence == 1) ? SEEK_CUR : SEEK_END);
    return (int64_t)os_seek(fd, off, w);
}

int64_t fast_rt_h_tell(int64_t fd64) {
    int fd = (int)fd64;
    FdSlot *s = find_slot(fd);
    if (s) flush_slot(s);
    int64_t pos = (int64_t)os_seek(fd, 0, SEEK_CUR);
    if (pos >= 0 && s && s->unget_ch >= 0 && pos > 0) pos--;
    return pos;
}

int64_t fast_rt_h_file_size(int64_t fd64) {
    int fd = (int)fd64;
    FdSlot *s = find_slot(fd);
    if (s) flush_slot(s);
    int64_t cur = (int64_t)os_seek(fd, 0, SEEK_CUR);
    if (cur < 0) return -1;
    int64_t end = (int64_t)os_seek(fd, 0, SEEK_END);
    os_seek(fd, cur, SEEK_SET);
    return end;
}

int8_t fast_rt_h_is_seekable(int64_t fd64) {
    int fd = (int)fd64;
    return (os_seek(fd, 0, SEEK_CUR) >= 0) ? 1 : 0;
}

int8_t fast_rt_h_is_open(int64_t fd64) {
    int fd = (int)fd64;
    if (fd == 0 || fd == 1 || fd == 2) return 1;
    return find_slot(fd) ? 1 : 0;
}

int8_t fast_rt_h_is_readable(int64_t fd64) {
    int fd = (int)fd64;
    if (fd == 0) return 1;
    FdSlot *s = find_slot(fd);
    if (!s) return 0;
    return (s->mode == 0 || s->mode == 3) ? 1 : 0;
}

int8_t fast_rt_h_is_writable(int64_t fd64) {
    int fd = (int)fd64;
    if (fd == 1 || fd == 2) return 1;
    FdSlot *s = find_slot(fd);
    if (!s) return 0;
    return (s->mode == 1 || s->mode == 2 || s->mode == 3) ? 1 : 0;
}

void fast_rt_h_set_buf(int64_t fd64, int64_t mode, int64_t sz) {
    FdSlot *s = find_or_alloc_slot((int)fd64);
    if (!s) return;
    flush_slot(s);
    s->buf_mode = (int)mode;
    s->buf_size = (int)sz;
}

int64_t fast_rt_h_get_buf(int64_t fd64) {
    FdSlot *s = find_slot((int)fd64);
    if (!s) return ((int)fd64 == 2) ? 0 : 2;
    return (int64_t)s->buf_mode;
}

int64_t fast_rt_get_errno(void) {
    return (int64_t)errno;
}

void fast_rt_set_errno(int64_t e) {
    errno = (int)e;
}

/* Structured catchable IOError state */
void fast_rt_io_try_enter(void) { io_try_depth++; }
void fast_rt_io_try_exit(void)  { if (io_try_depth > 0) io_try_depth--; }
int8_t fast_rt_io_has_err(void) { return fast_rt_io_err_flag; }
void fast_rt_io_clear_err(void) { fast_rt_io_err_flag = 0; }

static int64_t copy_trunc(char *dst, size_t cap, const char *src, int64_t len) {
    if (len <= 0) return 0;
    size_t n = (size_t)len;
    if (n >= cap) n = cap - 1;
    copy_bytes(dst, src, n);
    dst[n] = '\0';
    return (int64_t)n;
}

void fast_rt_io_raise(int64_t kind, int64_t h,
                      const char *loc, int64_t lLen,
                      const char *msg, int64_t mLen,
                      const char *file, int64_t fLen) {
    if (io_try_depth <= 0) {
        fast_rt_flush();
        tracked_finish(1);
        if (lLen > 0) { write_all(2, loc, (size_t)lLen); write_all(2, ": ", 2); }
        if (fLen > 0) { write_all(2, file, (size_t)fLen); write_all(2, ": ", 2); }
        if (mLen > 0) write_all(2, msg, (size_t)mLen);
        else write_all(2, "IOError", 7);
        write_all(2, "\n", 1);
        _exit(1);
    }
    io_err_kind = kind;
    io_err_handle = h;
    io_err_loc_len = copy_trunc(io_err_loc, sizeof(io_err_loc), loc, lLen);
    io_err_msg_len = copy_trunc(io_err_msg, sizeof(io_err_msg), msg, mLen);
    io_err_file_len = copy_trunc(io_err_file, sizeof(io_err_file), file, fLen);
    fast_rt_io_err_flag = 1;
}

int64_t fast_rt_io_err_kind(void)   { return io_err_kind; }
int64_t fast_rt_io_err_handle(void) { return io_err_handle; }
void fast_rt_io_err_loc(FastStr *out)  { out->ptr = io_err_loc;  out->len = io_err_loc_len; }
void fast_rt_io_err_msg(FastStr *out)  { out->ptr = io_err_msg;  out->len = io_err_msg_len; }
void fast_rt_io_err_file(FastStr *out) { out->ptr = io_err_file; out->len = io_err_file_len; }

/* Raw FFI memory helpers (zero libc dependencies) */
static void check_memory_range(int64_t addr, int64_t n) {
    /* Raw pointers require a trusted live object and extent. Reject cases
       that cannot denote any valid range, even on that assumption. */
    if (n < 0 || (n && (!addr || (uint64_t)n > UINTPTR_MAX - (uintptr_t)addr)))
        fast_rt_panic("invalid FFI memory range");
}

void fast_rt_copy_mem(int64_t dst, int64_t src, int64_t n) {
    check_memory_range(dst, n);
    check_memory_range(src, n);
    move_bytes((char *)(uintptr_t)dst, (const char *)(uintptr_t)src, (size_t)n);
}

void fast_rt_move_mem(int64_t dst, int64_t src, int64_t n) {
    fast_rt_copy_mem(dst, src, n);
}

void fast_rt_fill_mem(int64_t dst, int64_t byte_val, int64_t n) {
    check_memory_range(dst, n);
    unsigned char *d = (unsigned char *)(uintptr_t)dst;
    unsigned char v = (unsigned char)(byte_val & 0xFF);
    for (int64_t i = 0; i < n; i++) d[i] = v;
}

int64_t fast_rt_cstr_len(int64_t addr) {
    const char *s = (const char *)(uintptr_t)addr;
    if (!s) return 0;
    return (int64_t)cstr_len(s);
}
