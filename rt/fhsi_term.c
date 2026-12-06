/*
 * fhsi_term.c — Zero-malloc, zero-external-dependency terminal line editor
 * and persistent history for FastHs Interactive (fhsi).
 *
 * Linked ONLY into bin/fhsi via Haskell 2010 C FFI (rt/fastrt.o stays untouched).
 */

#include <stdint.h>
#include <stddef.h>

#ifdef _WIN32
#include <io.h>
#include <windows.h>
#else
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <termios.h>
#include <unistd.h>
#endif

#define FHSI_HIST_MAX 512
#define FHSI_LINE_MAX 4096

static char hist_buf[FHSI_HIST_MAX][FHSI_LINE_MAX];
static int  hist_len[FHSI_HIST_MAX];
static int  hist_count = 0;

static void t_memcpy(char *dst, const char *src, size_t n) {
    for (size_t i = 0; i < n; i++) dst[i] = src[i];
}

static void t_memmove(char *dst, const char *src, size_t n) {
    if (dst < src) {
        for (size_t i = 0; i < n; i++) dst[i] = src[i];
    } else if (dst > src) {
        for (size_t i = n; i > 0; i--) dst[i - 1] = src[i - 1];
    }
}

static size_t t_strlen(const char *s) {
    size_t n = 0;
    while (s && s[n]) n++;
    return n;
}

static int t_memeq(const char *a, const char *b, size_t n) {
    for (size_t i = 0; i < n; i++) {
        if (a[i] != b[i]) return 0;
    }
    return 1;
}

static int is_utf8_cont(unsigned char c) {
    return (c & 0xC0u) == 0x80u;
}

/* Display width of UTF-8 slice (counts codepoints, 2 cols for CJK/fullwidth). */
static int utf8_display_cols(const char *s, int len) {
    int cols = 0;
    int i = 0;
    while (i < len) {
        unsigned char c = (unsigned char)s[i];
        uint32_t cp = c;
        int step = 1;
        if (c < 0x80u) {
            cp = c; step = 1;
        } else if ((c & 0xE0u) == 0xC0u && i + 1 < len) {
            cp = ((uint32_t)(c & 0x1Fu) << 6) | (uint32_t)((unsigned char)s[i + 1] & 0x3Fu);
            step = 2;
        } else if ((c & 0xF0u) == 0xE0u && i + 2 < len) {
            cp = ((uint32_t)(c & 0x0Fu) << 12) |
                 ((uint32_t)((unsigned char)s[i + 1] & 0x3Fu) << 6) |
                 (uint32_t)((unsigned char)s[i + 2] & 0x3Fu);
            step = 3;
        } else if ((c & 0xF8u) == 0xF0u && i + 3 < len) {
            cp = ((uint32_t)(c & 0x07u) << 18) |
                 ((uint32_t)((unsigned char)s[i + 1] & 0x3Fu) << 12) |
                 ((uint32_t)((unsigned char)s[i + 2] & 0x3Fu) << 6) |
                 (uint32_t)((unsigned char)s[i + 3] & 0x3Fu);
            step = 4;
        }
        /* Wide East Asian / CJK ranges */
        if ((cp >= 0x1100u && cp <= 0x115Fu) ||
            (cp >= 0x2E80u && cp <= 0xA4CFu) ||
            (cp >= 0xAC00u && cp <= 0xD7A3u) ||
            (cp >= 0xF900u && cp <= 0xFAFFu) ||
            (cp >= 0xFE10u && cp <= 0xFE6Fu) ||
            (cp >= 0xFF00u && cp <= 0xFF60u) ||
            (cp >= 0xFFE0u && cp <= 0xFFE6u) ||
            (cp >= 0x20000u && cp <= 0x3FFFDu)) {
            cols += 2;
        } else {
            cols += 1;
        }
        i += step;
    }
    return cols;
}

static int utf8_prev_pos(const char *buf, int pos) {
    if (pos <= 0) return 0;
    pos--;
    while (pos > 0 && is_utf8_cont((unsigned char)buf[pos])) pos--;
    return pos;
}

static int utf8_next_pos(const char *buf, int len, int pos) {
    if (pos >= len) return len;
    pos++;
    while (pos < len && is_utf8_cont((unsigned char)buf[pos])) pos++;
    return pos;
}

void fhsi_term_add_history(const char *line, int32_t len) {
    if (!line || len <= 0) return;
    if (len >= FHSI_LINE_MAX) len = FHSI_LINE_MAX - 1;
    /* Ignore blank lines */
    int nonspace = 0;
    for (int i = 0; i < len; i++) {
        if (line[i] != ' ' && line[i] != '\t' && line[i] != '\r' && line[i] != '\n') {
            nonspace = 1;
            break;
        }
    }
    if (!nonspace) return;
    /* Skip consecutive duplicate */
    if (hist_count > 0 && hist_len[hist_count - 1] == len &&
        t_memeq(hist_buf[hist_count - 1], line, (size_t)len)) {
        return;
    }
    if (hist_count >= FHSI_HIST_MAX) {
        for (int i = 1; i < FHSI_HIST_MAX; i++) {
            t_memcpy(hist_buf[i - 1], hist_buf[i], (size_t)hist_len[i]);
            hist_buf[i - 1][hist_len[i]] = '\0';
            hist_len[i - 1] = hist_len[i];
        }
        hist_count = FHSI_HIST_MAX - 1;
    }
    t_memcpy(hist_buf[hist_count], line, (size_t)len);
    hist_buf[hist_count][len] = '\0';
    hist_len[hist_count] = len;
    hist_count++;
}

#ifndef _WIN32

static int resolve_hist_path(char *out, size_t cap) {
    const char *override = getenv("FHSI_HISTFILE");
    if (override && override[0]) {
        size_t n = t_strlen(override);
        if (n + 1 > cap) return 0;
        t_memcpy(out, override, n + 1);
        return 1;
    }
    const char *home = getenv("HOME");
    if (!home || !home[0]) return 0;
    const char *suffix = "/.fhsi_history";
    size_t hn = t_strlen(home);
    size_t sn = t_strlen(suffix);
    if (hn + sn + 1 > cap) return 0;
    t_memcpy(out, home, hn);
    t_memcpy(out + hn, suffix, sn + 1);
    return 1;
}

static void write_all(int fd, const char *p, size_t n) {
    size_t off = 0;
    while (off < n) {
        ssize_t r = write(fd, p + off, n - off);
        if (r < 0) {
            if (errno == EINTR) continue;
            break;
        }
        off += (size_t)r;
    }
}

void fhsi_term_init(void) {
    char path[1024];
    if (!resolve_hist_path(path, sizeof(path))) return;
    int fd = open(path, O_RDONLY);
    if (fd < 0) return;
    char rbuf[4096];
    char line[FHSI_LINE_MAX];
    int llen = 0;
    for (;;) {
        ssize_t n = read(fd, rbuf, sizeof(rbuf));
        if (n < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (n == 0) break;
        for (ssize_t i = 0; i < n; i++) {
            char c = rbuf[i];
            if (c == '\n') {
                if (llen > 0 && line[llen - 1] == '\r') llen--;
                fhsi_term_add_history(line, llen);
                llen = 0;
            } else if (llen < FHSI_LINE_MAX - 1) {
                line[llen++] = c;
            }
        }
    }
    if (llen > 0) fhsi_term_add_history(line, llen);
    close(fd);
}

void fhsi_term_save_history(void) {
    char path[1024];
    if (!resolve_hist_path(path, sizeof(path))) return;
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) return;
    for (int i = 0; i < hist_count; i++) {
        write_all(fd, hist_buf[i], (size_t)hist_len[i]);
        write_all(fd, "\n", 1);
    }
    close(fd);
}

int32_t fhsi_term_is_tty(void) {
    return (isatty(0) && isatty(1)) ? 1 : 0;
}

static int read_byte(unsigned char *out) {
    for (;;) {
        ssize_t r = read(0, out, 1);
        if (r == 1) return 1;
        if (r == 0) return 0;
        if (errno == EINTR) continue;
        return 0;
    }
}

static int fmt_uint(char *dst, int val) {
    char tmp[16];
    int k = 0;
    if (val <= 0) {
        dst[0] = '0';
        return 1;
    }
    while (val > 0) {
        tmp[k++] = (char)('0' + (val % 10));
        val /= 10;
    }
    for (int i = 0; i < k; i++) dst[i] = tmp[k - 1 - i];
    return k;
}

static void refresh_line(const char *prompt, int plen, const char *buf, int len, int pos) {
    static char out[FHSI_LINE_MAX + 512];
    int k = 0;
    out[k++] = '\r';
    if (plen > 256) plen = 256;
    t_memcpy(out + k, prompt, (size_t)plen);
    k += plen;
    int maxb = (int)sizeof(out) - k - 64;
    int blen = len < maxb ? len : maxb;
    t_memcpy(out + k, buf, (size_t)blen);
    k += blen;
    /* Clear from cursor to end of line */
    out[k++] = '\x1b'; out[k++] = '['; out[k++] = '0'; out[k++] = 'K';
    /* Move cursor back to exact display column */
    out[k++] = '\r';
    int col = utf8_display_cols(prompt, plen) + utf8_display_cols(buf, pos);
    if (col > 0) {
        out[k++] = '\x1b'; out[k++] = '[';
        k += fmt_uint(out + k, col);
        out[k++] = 'C';
    }
    write_all(1, out, (size_t)k);
}

static void try_complete_cmd(char *buf, int *len, int *pos, int cap) {
    static const char *cmds[] = {
        ":type ", ":kind ", ":info ", ":browse ", ":load ", ":reload",
        ":module ", ":show ", ":set ", ":unset ", ":clear", ":reset",
        ":help", ":quit", NULL
    };
    if (*len <= 0 || buf[0] != ':' || *pos != *len) return;
    const char *match = NULL;
    int matches = 0;
    for (int i = 0; cmds[i]; i++) {
        size_t cl = t_strlen(cmds[i]);
        if ((int)cl >= *len && t_memeq(cmds[i], buf, (size_t)(*len))) {
            match = cmds[i];
            matches++;
        }
    }
    if (matches == 1 && match) {
        int ml = (int)t_strlen(match);
        if (ml < cap) {
            t_memcpy(buf, match, (size_t)ml);
            *len = ml;
            *pos = ml;
        }
    }
}

/*
 * Returns:
 *   >= 0 : line length copied into out_buf (without trailing newline)
 *   -1   : EOF (Ctrl-D on empty line or closed stdin)
 *   -2   : cancelled via Ctrl-C
 */
int32_t fhsi_term_readline(const char *prompt, int32_t plen, char *out_buf, int32_t out_cap) {
    struct termios orig, raw;
    if (tcgetattr(0, &orig) < 0) return -1;
    raw = orig;
    raw.c_iflag &= (tcflag_t)~(BRKINT | ICRNL | INPCK | ISTRIP | IXON);
    raw.c_oflag &= (tcflag_t)~(OPOST);
    raw.c_cflag |= (tcflag_t)(CS8);
    raw.c_lflag &= (tcflag_t)~(ECHO | ICANON | IEXTEN | ISIG);
    raw.c_cc[VMIN] = 1;
    raw.c_cc[VTIME] = 0;
    if (tcsetattr(0, TCSAFLUSH, &raw) < 0) return -1;

    static char buf[FHSI_LINE_MAX];
    static char draft[FHSI_LINE_MAX];
    int max_len = FHSI_LINE_MAX - 1;
    if (out_cap - 1 < max_len) max_len = out_cap - 1;
    if (max_len < 1) max_len = 1;

    int len = 0;
    int pos = 0;
    int draft_len = 0;
    int hist_idx = hist_count; /* hist_count means editing live draft */

    refresh_line(prompt, plen, buf, len, pos);

    int32_t result = -1;
    for (;;) {
        unsigned char c = 0;
        if (!read_byte(&c)) {
            result = (len > 0) ? len : -1;
            break;
        }

        if (c == '\r' || c == '\n') {
            refresh_line(prompt, plen, buf, len, len);
            write_all(1, "\r\n", 2);
            result = len;
            break;
        } else if (c == 3) { /* Ctrl-C */
            write_all(1, "^C\r\n", 4);
            result = -2;
            break;
        } else if (c == 4) { /* Ctrl-D */
            if (len == 0) {
                write_all(1, "\r\n", 2);
                result = -1;
                break;
            } else if (pos < len) {
                int nxt = utf8_next_pos(buf, len, pos);
                t_memmove(buf + pos, buf + nxt, (size_t)(len - nxt));
                len -= (nxt - pos);
                refresh_line(prompt, plen, buf, len, pos);
            }
        } else if (c == 127 || c == 8) { /* Backspace */
            if (pos > 0) {
                int prev = utf8_prev_pos(buf, pos);
                t_memmove(buf + prev, buf + pos, (size_t)(len - pos));
                len -= (pos - prev);
                pos = prev;
                refresh_line(prompt, plen, buf, len, pos);
            }
        } else if (c == 1) { /* Ctrl-A (Home) */
            pos = 0;
            refresh_line(prompt, plen, buf, len, pos);
        } else if (c == 5) { /* Ctrl-E (End) */
            pos = len;
            refresh_line(prompt, plen, buf, len, pos);
        } else if (c == 2) { /* Ctrl-B (Left) */
            if (pos > 0) { pos = utf8_prev_pos(buf, pos); refresh_line(prompt, plen, buf, len, pos); }
        } else if (c == 6) { /* Ctrl-F (Right) */
            if (pos < len) { pos = utf8_next_pos(buf, len, pos); refresh_line(prompt, plen, buf, len, pos); }
        } else if (c == 16) { /* Ctrl-P (Up history) */
            if (hist_idx > 0) {
                if (hist_idx == hist_count) {
                    t_memcpy(draft, buf, (size_t)len);
                    draft_len = len;
                }
                hist_idx--;
                len = hist_len[hist_idx] < max_len ? hist_len[hist_idx] : max_len;
                t_memcpy(buf, hist_buf[hist_idx], (size_t)len);
                pos = len;
                refresh_line(prompt, plen, buf, len, pos);
            }
        } else if (c == 14) { /* Ctrl-N (Down history) */
            if (hist_idx < hist_count) {
                hist_idx++;
                if (hist_idx == hist_count) {
                    len = draft_len;
                    t_memcpy(buf, draft, (size_t)len);
                } else {
                    len = hist_len[hist_idx] < max_len ? hist_len[hist_idx] : max_len;
                    t_memcpy(buf, hist_buf[hist_idx], (size_t)len);
                }
                pos = len;
                refresh_line(prompt, plen, buf, len, pos);
            }
        } else if (c == 21) { /* Ctrl-U (kill to start) */
            if (pos > 0) {
                t_memmove(buf, buf + pos, (size_t)(len - pos));
                len -= pos;
                pos = 0;
                refresh_line(prompt, plen, buf, len, pos);
            }
        } else if (c == 11) { /* Ctrl-K (kill to end) */
            len = pos;
            refresh_line(prompt, plen, buf, len, pos);
        } else if (c == 23) { /* Ctrl-W (delete previous word) */
            if (pos > 0) {
                int p = pos;
                while (p > 0 && buf[p - 1] == ' ') p--;
                while (p > 0 && buf[p - 1] != ' ') p = utf8_prev_pos(buf, p);
                t_memmove(buf + p, buf + pos, (size_t)(len - pos));
                len -= (pos - p);
                pos = p;
                refresh_line(prompt, plen, buf, len, pos);
            }
        } else if (c == 12) { /* Ctrl-L (clear screen) */
            write_all(1, "\x1b[H\x1b[2J", 7);
            refresh_line(prompt, plen, buf, len, pos);
        } else if (c == 9) { /* Tab */
            try_complete_cmd(buf, &len, &pos, max_len);
            refresh_line(prompt, plen, buf, len, pos);
        } else if (c == 27) { /* ESC sequence */
            unsigned char s0 = 0, s1 = 0;
            if (!read_byte(&s0)) continue;
            if (!read_byte(&s1)) continue;
            if (s0 == '[' || s0 == 'O') {
                if (s1 >= '0' && s1 <= '9') {
                    unsigned char s2 = 0;
                    if (!read_byte(&s2)) continue;
                    /* Handle modifier sequences like \x1b[1;5C */
                    while (s2 != '~' && !(s2 >= 'A' && s2 <= 'Z') && !(s2 >= 'a' && s2 <= 'z')) {
                        if (!read_byte(&s2)) break;
                    }
                    if (s2 == '~') {
                        if (s1 == '3' && pos < len) { /* Delete */
                            int nxt = utf8_next_pos(buf, len, pos);
                            t_memmove(buf + pos, buf + nxt, (size_t)(len - nxt));
                            len -= (nxt - pos);
                            refresh_line(prompt, plen, buf, len, pos);
                        } else if (s1 == '1' || s1 == '7') { /* Home */
                            pos = 0;
                            refresh_line(prompt, plen, buf, len, pos);
                        } else if (s1 == '4' || s1 == '8') { /* End */
                            pos = len;
                            refresh_line(prompt, plen, buf, len, pos);
                        }
                    } else if (s2 == 'C') { /* Ctrl-Right: next word */
                        while (pos < len && buf[pos] == ' ') pos++;
                        while (pos < len && buf[pos] != ' ') pos = utf8_next_pos(buf, len, pos);
                        refresh_line(prompt, plen, buf, len, pos);
                    } else if (s2 == 'D') { /* Ctrl-Left: prev word */
                        while (pos > 0 && buf[pos - 1] == ' ') pos--;
                        while (pos > 0 && buf[pos - 1] != ' ') pos = utf8_prev_pos(buf, pos);
                        refresh_line(prompt, plen, buf, len, pos);
                    }
                } else if (s1 == 'A') { /* Up arrow */
                    if (hist_idx > 0) {
                        if (hist_idx == hist_count) {
                            t_memcpy(draft, buf, (size_t)len);
                            draft_len = len;
                        }
                        hist_idx--;
                        len = hist_len[hist_idx] < max_len ? hist_len[hist_idx] : max_len;
                        t_memcpy(buf, hist_buf[hist_idx], (size_t)len);
                        pos = len;
                        refresh_line(prompt, plen, buf, len, pos);
                    }
                } else if (s1 == 'B') { /* Down arrow */
                    if (hist_idx < hist_count) {
                        hist_idx++;
                        if (hist_idx == hist_count) {
                            len = draft_len;
                            t_memcpy(buf, draft, (size_t)len);
                        } else {
                            len = hist_len[hist_idx] < max_len ? hist_len[hist_idx] : max_len;
                            t_memcpy(buf, hist_buf[hist_idx], (size_t)len);
                        }
                        pos = len;
                        refresh_line(prompt, plen, buf, len, pos);
                    }
                } else if (s1 == 'C') { /* Right arrow */
                    if (pos < len) {
                        pos = utf8_next_pos(buf, len, pos);
                        refresh_line(prompt, plen, buf, len, pos);
                    }
                } else if (s1 == 'D') { /* Left arrow */
                    if (pos > 0) {
                        pos = utf8_prev_pos(buf, pos);
                        refresh_line(prompt, plen, buf, len, pos);
                    }
                } else if (s1 == 'H') { /* Home */
                    pos = 0;
                    refresh_line(prompt, plen, buf, len, pos);
                } else if (s1 == 'F') { /* End */
                    pos = len;
                    refresh_line(prompt, plen, buf, len, pos);
                }
            }
        } else if (c >= 32) {
            /* Printable ASCII or UTF-8 lead/continuation byte */
            int seq_len = 1;
            unsigned char seq[4];
            seq[0] = c;
            if (c >= 0xC0u) {
                if ((c & 0xE0u) == 0xC0u) seq_len = 2;
                else if ((c & 0xF0u) == 0xE0u) seq_len = 3;
                else if ((c & 0xF8u) == 0xF0u) seq_len = 4;
                for (int i = 1; i < seq_len; i++) {
                    if (!read_byte(&seq[i])) { seq_len = i; break; }
                }
            }
            if (len + seq_len <= max_len) {
                t_memmove(buf + pos + seq_len, buf + pos, (size_t)(len - pos));
                for (int i = 0; i < seq_len; i++) buf[pos + i] = (char)seq[i];
                len += seq_len;
                pos += seq_len;
                refresh_line(prompt, plen, buf, len, pos);
            }
        }
    }

    tcsetattr(0, TCSAFLUSH, &orig);
    if (result > 0 && out_buf) {
        t_memcpy(out_buf, buf, (size_t)result);
    }
    return result;
}

#else /* _WIN32 */

void fhsi_term_init(void) {}
void fhsi_term_save_history(void) {}

/* Windows console already provides built-in Up/Down line editing in cooked mode. */
int32_t fhsi_term_is_tty(void) {
    return 0;
}

int32_t fhsi_term_readline(const char *prompt, int32_t plen, char *out_buf, int32_t out_cap) {
    (void)prompt; (void)plen; (void)out_buf; (void)out_cap;
    return -1;
}

#endif
