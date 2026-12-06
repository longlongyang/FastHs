/*
 * fhsi_term.c — Zero-malloc, zero-external-dependency terminal line editor,
 * Tab completion (modules, files, commands, symbols), and persistent history
 * for FastHs Interactive (fhsi).
 *
 * Linked ONLY into bin/fhsi via Haskell 2010 C FFI (rt/fastrt.o stays untouched).
 */

#include <stdint.h>
#include <stddef.h>

#ifdef _WIN32
#include <io.h>
#include <windows.h>
#else
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <termios.h>
#include <unistd.h>
#endif

#define FHSI_HIST_MAX 512
#define FHSI_LINE_MAX 4096
#define FHSI_DIRS_MAX 32
#define FHSI_PATH_MAX 512
#define FHSI_SYMS_MAX 256
#define FHSI_SYM_LEN  128
#define FHSI_CAND_MAX 256
#define FHSI_CAND_LEN 160

static char hist_buf[FHSI_HIST_MAX][FHSI_LINE_MAX];
static int  hist_len[FHSI_HIST_MAX];
static int  hist_count = 0;

static char search_dirs[FHSI_DIRS_MAX][FHSI_PATH_MAX];
static int  search_dir_count = 0;

static char session_syms[FHSI_SYMS_MAX][FHSI_SYM_LEN];
static int  session_sym_count = 0;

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

static int t_strcmp(const char *a, const char *b) {
    while (*a && *a == *b) { a++; b++; }
    return (int)(unsigned char)*a - (int)(unsigned char)*b;
}

static int is_utf8_cont(unsigned char c) {
    return (c & 0xC0u) == 0x80u;
}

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

void fhsi_term_clear_search_dirs(void) {
    search_dir_count = 0;
}

void fhsi_term_add_search_dir(const char *dir, int32_t len) {
    if (!dir || len <= 0 || search_dir_count >= FHSI_DIRS_MAX) return;
    if (len >= FHSI_PATH_MAX) len = FHSI_PATH_MAX - 1;
    for (int i = 0; i < search_dir_count; i++) {
        if ((int)t_strlen(search_dirs[i]) == len && t_memeq(search_dirs[i], dir, (size_t)len)) return;
    }
    t_memcpy(search_dirs[search_dir_count], dir, (size_t)len);
    search_dirs[search_dir_count][len] = '\0';
    search_dir_count++;
}

void fhsi_term_clear_session_syms(void) {
    session_sym_count = 0;
}

void fhsi_term_add_session_sym(const char *sym, int32_t len) {
    if (!sym || len <= 0 || session_sym_count >= FHSI_SYMS_MAX) return;
    if (len >= FHSI_SYM_LEN) len = FHSI_SYM_LEN - 1;
    for (int i = 0; i < session_sym_count; i++) {
        if ((int)t_strlen(session_syms[i]) == len && t_memeq(session_syms[i], sym, (size_t)len)) return;
    }
    t_memcpy(session_syms[session_sym_count], sym, (size_t)len);
    session_syms[session_sym_count][len] = '\0';
    session_sym_count++;
}

void fhsi_term_add_history(const char *line, int32_t len) {
    if (!line || len <= 0) return;
    if (len >= FHSI_LINE_MAX) len = FHSI_LINE_MAX - 1;
    int nonspace = 0;
    for (int i = 0; i < len; i++) {
        if (line[i] != ' ' && line[i] != '\t' && line[i] != '\r' && line[i] != '\n') {
            nonspace = 1;
            break;
        }
    }
    if (!nonspace) return;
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
    out[k++] = '\x1b'; out[k++] = '['; out[k++] = '0'; out[k++] = 'K';
    out[k++] = '\r';
    int col = utf8_display_cols(prompt, plen) + utf8_display_cols(buf, pos);
    if (col > 0) {
        out[k++] = '\x1b'; out[k++] = '[';
        k += fmt_uint(out + k, col);
        out[k++] = 'C';
    }
    write_all(1, out, (size_t)k);
}

/* =========================================================================
 * Tab Completion Engine (modules, files, commands, subcommands, symbols)
 * ========================================================================= */

static char cand_buf[FHSI_CAND_MAX][FHSI_CAND_LEN];
static int  cand_count = 0;

static void cand_reset(void) {
    cand_count = 0;
}

static void cand_add(const char *s, int slen) {
    if (!s || slen <= 0 || cand_count >= FHSI_CAND_MAX) return;
    if (slen >= FHSI_CAND_LEN) slen = FHSI_CAND_LEN - 1;
    for (int i = 0; i < cand_count; i++) {
        if ((int)t_strlen(cand_buf[i]) == slen && t_memeq(cand_buf[i], s, (size_t)slen)) return;
    }
    t_memcpy(cand_buf[cand_count], s, (size_t)slen);
    cand_buf[cand_count][slen] = '\0';
    cand_count++;
}

static void cand_add_prefix(const char *s, const char *pfx, int pfx_len) {
    int slen = (int)t_strlen(s);
    if (slen >= pfx_len && t_memeq(s, pfx, (size_t)pfx_len)) {
        cand_add(s, slen);
    }
}

static void cand_sort(void) {
    char tmp[FHSI_CAND_LEN];
    for (int i = 1; i < cand_count; i++) {
        t_memcpy(tmp, cand_buf[i], t_strlen(cand_buf[i]) + 1);
        int j = i - 1;
        while (j >= 0 && t_strcmp(cand_buf[j], tmp) > 0) {
            t_memcpy(cand_buf[j + 1], cand_buf[j], t_strlen(cand_buf[j]) + 1);
            j--;
        }
        t_memcpy(cand_buf[j + 1], tmp, t_strlen(tmp) + 1);
    }
}

static int is_mod_head_char(char c) {
    return c >= 'A' && c <= 'Z';
}

static int is_ident_char(char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
           (c >= '0' && c <= '9') || c == '_' || c == '\'';
}

static int is_mod_char(char c) {
    return is_ident_char(c) || c == '.';
}

static int skip_ignored_dir(const char *name) {
    static const char *ignored[] = {
        ".", "..", ".git", "bin", "build", "bootstrap", "docs", "tests", "bench", "rt", NULL
    };
    for (int i = 0; ignored[i]; i++) {
        if (t_strcmp(name, ignored[i]) == 0) return 1;
    }
    return name[0] == '.';
}

static void scan_modules_dir(const char *dir_path, const char *mod_pfx, int depth,
                             const char *want_pfx, int want_len) {
    if (depth > 4 || cand_count >= FHSI_CAND_MAX) return;
    DIR *dp = opendir(dir_path);
    if (!dp) return;
    struct dirent *de;
    char child[FHSI_PATH_MAX];
    char mname[FHSI_CAND_LEN];
    int dlen = (int)t_strlen(dir_path);
    int mplen = (int)t_strlen(mod_pfx);
    while ((de = readdir(dp)) != NULL) {
        const char *nm = de->d_name;
        if (nm[0] == '.') continue;
        if (depth == 0 && skip_ignored_dir(nm)) continue;
        int nlen = (int)t_strlen(nm);
        if (dlen + 1 + nlen + 1 >= FHSI_PATH_MAX) continue;
        t_memcpy(child, dir_path, (size_t)dlen);
        int cpos = dlen;
        if (cpos > 0 && child[cpos - 1] != '/') child[cpos++] = '/';
        t_memcpy(child + cpos, nm, (size_t)nlen + 1);

        struct stat st;
        if (stat(child, &st) != 0) continue;
        if (S_ISDIR(st.st_mode)) {
            if (!is_mod_head_char(nm[0])) continue;
            if (mplen + nlen + 2 >= FHSI_CAND_LEN) continue;
            t_memcpy(mname, mod_pfx, (size_t)mplen);
            t_memcpy(mname + mplen, nm, (size_t)nlen);
            mname[mplen + nlen] = '.';
            mname[mplen + nlen + 1] = '\0';
            /* Prune directory scan early if prefix cannot match */
            int ml = mplen + nlen + 1;
            int cmp_n = ml < want_len ? ml : want_len;
            if (cmp_n == 0 || t_memeq(mname, want_pfx, (size_t)cmp_n)) {
                scan_modules_dir(child, mname, depth + 1, want_pfx, want_len);
            }
        } else if (S_ISREG(st.st_mode)) {
            int ext = 0;
            if (nlen > 3 && t_memeq(nm + nlen - 3, ".hs", 3)) ext = 3;
            else if (nlen > 4 && t_memeq(nm + nlen - 4, ".lhs", 4)) ext = 4;
            if (ext == 0 || !is_mod_head_char(nm[0])) continue;
            int stem = nlen - ext;
            if (mplen + stem + 1 >= FHSI_CAND_LEN) continue;
            t_memcpy(mname, mod_pfx, (size_t)mplen);
            t_memcpy(mname + mplen, nm, (size_t)stem);
            mname[mplen + stem] = '\0';
            cand_add_prefix(mname, want_pfx, want_len);
        }
    }
    closedir(dp);
}

static void collect_module_candidates(const char *pfx, int pfx_len) {
    for (int i = 0; i < search_dir_count; i++) {
        scan_modules_dir(search_dirs[i], "", 0, pfx, pfx_len);
    }
}

static void collect_path_candidates(const char *pfx, int pfx_len) {
    int slash = -1;
    for (int i = pfx_len - 1; i >= 0; i--) {
        if (pfx[i] == '/') { slash = i; break; }
    }
    char dir[FHSI_PATH_MAX];
    const char *base_pfx;
    int base_len;
    int dir_prefix_len;
    if (slash < 0) {
        dir[0] = '.'; dir[1] = '\0';
        base_pfx = pfx;
        base_len = pfx_len;
        dir_prefix_len = 0;
    } else {
        int dl = (slash == 0) ? 1 : slash;
        if (dl >= FHSI_PATH_MAX) return;
        t_memcpy(dir, pfx, (size_t)dl);
        dir[dl] = '\0';
        base_pfx = pfx + slash + 1;
        base_len = pfx_len - (slash + 1);
        dir_prefix_len = slash + 1;
    }
    DIR *dp = opendir(dir);
    if (!dp) return;
    struct dirent *de;
    char full[FHSI_PATH_MAX];
    char cand[FHSI_CAND_LEN];
    int dlen = (int)t_strlen(dir);
    while ((de = readdir(dp)) != NULL) {
        const char *nm = de->d_name;
        if (nm[0] == '.' && (base_len == 0 || base_pfx[0] != '.')) continue;
        if (t_strcmp(nm, ".") == 0 || t_strcmp(nm, "..") == 0) continue;
        int nlen = (int)t_strlen(nm);
        if (nlen < base_len || !t_memeq(nm, base_pfx, (size_t)base_len)) continue;
        if (dlen + 1 + nlen + 1 >= FHSI_PATH_MAX) continue;
        t_memcpy(full, dir, (size_t)dlen);
        int fp = dlen;
        if (fp > 0 && full[fp - 1] != '/') full[fp++] = '/';
        t_memcpy(full + fp, nm, (size_t)nlen + 1);
        struct stat st;
        int is_dir = (stat(full, &st) == 0 && S_ISDIR(st.st_mode));
        int clen = dir_prefix_len + nlen + (is_dir ? 1 : 0);
        if (clen >= FHSI_CAND_LEN) continue;
        if (dir_prefix_len > 0) t_memcpy(cand, pfx, (size_t)dir_prefix_len);
        t_memcpy(cand + dir_prefix_len, nm, (size_t)nlen);
        if (is_dir) cand[dir_prefix_len + nlen] = '/';
        cand[clen] = '\0';
        cand_add(cand, clen);
    }
    closedir(dp);
}

static void collect_ident_candidates(const char *pfx, int pfx_len) {
    static const char *builtins[] = {
        "Alternative", "Applicative", "Bool", "Bounded", "Char", "Double", "Either",
        "Enum", "Eq", "False", "Float", "Floating", "Foldable", "Fractional", "Functor",
        "IO", "Int", "Integer", "Integral", "Just", "Left", "Maybe", "Monad", "MonadFail",
        "MonadPlus", "Monoid", "Nothing", "Num", "Ord", "Ordering", "Read", "Right",
        "Semigroup", "Show", "Str", "String", "Traversable", "True",
        "abs", "all", "and", "any", "break", "compare", "concat", "concatMap", "const",
        "curry", "div", "divMod", "drop", "dropWhile", "elem", "enumFromTo", "error",
        "even", "filter", "flip", "fmap", "foldMap", "foldl", "foldl'", "foldl1",
        "foldr", "foldr'", "foldr1", "fromEnum", "fromInteger", "fromIntegral", "fst",
        "getLine", "head", "id", "init", "iterate", "last", "length", "lines", "lookup",
        "map", "mapM", "mapM_", "max", "maxBound", "maximum", "mappend", "mconcat",
        "mempty", "min", "minBound", "minimum", "mod", "negate", "newRef", "not",
        "notElem", "null", "odd", "or", "otherwise", "pred", "print", "printInt",
        "product", "pure", "putStr", "putStrLn", "quot", "quotRem", "read", "readFile",
        "readInt", "readRef", "rem", "repeat", "replicate", "return", "reverse",
        "scanl", "scanr", "seq", "sequence", "sequence_", "show", "showInt", "snd",
        "span", "splitAt", "strAppend", "strConcat", "strEq", "strLen", "strSlice",
        "succ", "sum", "tail", "take", "takeWhile", "toEnum", "traverse", "uncurry",
        "undefined", "unlines", "until", "unwords", "unzip", "withRegion", "words",
        "writeFile", "writeRef", "zip", "zipWith", NULL
    };
    for (int i = 0; i < session_sym_count; i++) {
        cand_add_prefix(session_syms[i], pfx, pfx_len);
    }
    for (int i = 0; builtins[i]; i++) {
        cand_add_prefix(builtins[i], pfx, pfx_len);
    }
}

static void print_candidates(void) {
    if (cand_count <= 0) return;
    int maxw = 0;
    for (int i = 0; i < cand_count; i++) {
        int l = (int)t_strlen(cand_buf[i]);
        if (l > maxw) maxw = l;
    }
    int colw = maxw + 2;
    if (colw < 8) colw = 8;
    int ncols = 80 / colw;
    if (ncols < 1) ncols = 1;
    write_all(1, "\r\n", 2);
    char pad[160];
    for (int i = 0; i < (int)sizeof(pad); i++) pad[i] = ' ';
    int shown = cand_count > 60 ? 60 : cand_count;
    for (int i = 0; i < shown; i++) {
        int l = (int)t_strlen(cand_buf[i]);
        write_all(1, cand_buf[i], (size_t)l);
        if ((i + 1) % ncols == 0 || i + 1 == shown) {
            write_all(1, "\r\n", 2);
        } else {
            int sp = colw - l;
            if (sp < 1) sp = 1;
            if (sp > (int)sizeof(pad)) sp = (int)sizeof(pad);
            write_all(1, pad, (size_t)sp);
        }
    }
    if (cand_count > shown) {
        write_all(1, "... (", 5);
        char nb[16];
        int nl = fmt_uint(nb, cand_count - shown);
        write_all(1, nb, (size_t)nl);
        write_all(1, " more)\r\n", 8);
    }
}

static int skip_ws(const char *buf, int len, int i) {
    while (i < len && (buf[i] == ' ' || buf[i] == '\t')) i++;
    return i;
}

static int match_kw_at(const char *buf, int len, int i, const char *kw) {
    int kl = (int)t_strlen(kw);
    if (i + kl > len || !t_memeq(buf + i, kw, (size_t)kl)) return -1;
    if (i + kl < len && buf[i + kl] != ' ' && buf[i + kl] != '\t') return -1;
    return i + kl;
}

static void handle_tab(const char *prompt, int plen, char *buf, int *len, int *pos, int cap) {
    static const char *colon_cmds[] = {
        ":type ", ":kind ", ":info ", ":browse ", ":load ", ":reload",
        ":module ", ":show ", ":set ", ":unset ", ":clear", ":reset",
        ":help", ":quit", NULL
    };
    static const char *show_opts[] = { "bindings", "imports", "modules", "options", NULL };
    static const char *set_opts[]  = { "-O0", "-O1", "-O2", "-Wall", "-Wno-all", "+region ", "prompt ", NULL };

    int cur = *pos;
    int s0 = skip_ws(buf, cur, 0);
    int tok_start = cur;
    int mode = 0; /* 1=colon, 2=module, 3=path, 4=show, 5=set, 6=ident */
    int kw_end;

    cand_reset();

    if (s0 < cur && buf[s0] == ':') {
        /* Check if still typing the :command name itself */
        int has_sp = 0;
        for (int i = s0; i < cur; i++) {
            if (buf[i] == ' ' || buf[i] == '\t') { has_sp = 1; break; }
        }
        if (!has_sp) {
            mode = 1;
            tok_start = s0;
            for (int i = 0; colon_cmds[i]; i++) {
                cand_add_prefix(colon_cmds[i], buf + tok_start, cur - tok_start);
            }
        } else if ((kw_end = match_kw_at(buf, cur, s0, ":l")) >= 0 ||
                   (kw_end = match_kw_at(buf, cur, s0, ":load")) >= 0) {
            mode = 3;
            tok_start = skip_ws(buf, cur, kw_end);
            collect_path_candidates(buf + tok_start, cur - tok_start);
        } else if ((kw_end = match_kw_at(buf, cur, s0, ":b")) >= 0 ||
                   (kw_end = match_kw_at(buf, cur, s0, ":browse")) >= 0) {
            mode = 2;
            tok_start = skip_ws(buf, cur, kw_end);
            collect_module_candidates(buf + tok_start, cur - tok_start);
        } else if ((kw_end = match_kw_at(buf, cur, s0, ":m")) >= 0 ||
                   (kw_end = match_kw_at(buf, cur, s0, ":module")) >= 0) {
            mode = 2;
            tok_start = cur;
            while (tok_start > kw_end && is_mod_char(buf[tok_start - 1])) tok_start--;
            collect_module_candidates(buf + tok_start, cur - tok_start);
        } else if ((kw_end = match_kw_at(buf, cur, s0, ":show")) >= 0) {
            mode = 4;
            tok_start = skip_ws(buf, cur, kw_end);
            for (int i = 0; show_opts[i]; i++) {
                cand_add_prefix(show_opts[i], buf + tok_start, cur - tok_start);
            }
        } else if ((kw_end = match_kw_at(buf, cur, s0, ":set")) >= 0) {
            mode = 5;
            tok_start = skip_ws(buf, cur, kw_end);
            for (int i = 0; set_opts[i]; i++) {
                cand_add_prefix(set_opts[i], buf + tok_start, cur - tok_start);
            }
        } else {
            mode = 6;
            tok_start = cur;
            while (tok_start > 0 && is_ident_char(buf[tok_start - 1])) tok_start--;
            if (cur > tok_start) collect_ident_candidates(buf + tok_start, cur - tok_start);
        }
    } else if ((kw_end = match_kw_at(buf, cur, s0, "import")) >= 0 && kw_end < cur) {
        int p1 = skip_ws(buf, cur, kw_end);
        int q_end = match_kw_at(buf, cur, p1, "qualified");
        int p2 = (q_end >= 0 && q_end < cur) ? skip_ws(buf, cur, q_end) : p1;
        /* Only complete module name before any `(`, `as`, or `hiding` */
        int ok_mod = 1;
        for (int i = p2; i < cur; i++) {
            if (!is_mod_char(buf[i])) { ok_mod = 0; break; }
        }
        if (ok_mod) {
            mode = 2;
            tok_start = p2;
            collect_module_candidates(buf + tok_start, cur - tok_start);
        }
    } else {
        mode = 6;
        tok_start = cur;
        while (tok_start > 0 && is_ident_char(buf[tok_start - 1])) tok_start--;
        if (cur > tok_start) collect_ident_candidates(buf + tok_start, cur - tok_start);
    }

    (void)mode;
    if (cand_count == 0) return;
    cand_sort();

    /* Compute longest common prefix across all matches */
    int lcp = (int)t_strlen(cand_buf[0]);
    for (int i = 1; i < cand_count; i++) {
        int j = 0;
        while (j < lcp && cand_buf[i][j] && cand_buf[0][j] == cand_buf[i][j]) j++;
        lcp = j;
    }

    int pfx_len = cur - tok_start;
    if (lcp > pfx_len) {
        int delta = lcp - pfx_len;
        if (*len + delta <= cap) {
            t_memmove(buf + cur + delta, buf + cur, (size_t)(*len - cur));
            t_memcpy(buf + tok_start, cand_buf[0], (size_t)lcp);
            *len += delta;
            *pos += delta;
        }
    }

    if (cand_count > 1) {
        refresh_line(prompt, plen, buf, *len, *len);
        print_candidates();
    }
    refresh_line(prompt, plen, buf, *len, *pos);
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
    if (tcsetattr(0, TCSADRAIN, &raw) < 0) return -1;

    static char buf[FHSI_LINE_MAX];
    static char draft[FHSI_LINE_MAX];
    int max_len = FHSI_LINE_MAX - 1;
    if (out_cap - 1 < max_len) max_len = out_cap - 1;
    if (max_len < 1) max_len = 1;

    int len = 0;
    int pos = 0;
    int draft_len = 0;
    int hist_idx = hist_count;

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
        } else if (c == 21) { /* Ctrl-U */
            if (pos > 0) {
                t_memmove(buf, buf + pos, (size_t)(len - pos));
                len -= pos;
                pos = 0;
                refresh_line(prompt, plen, buf, len, pos);
            }
        } else if (c == 11) { /* Ctrl-K */
            len = pos;
            refresh_line(prompt, plen, buf, len, pos);
        } else if (c == 23) { /* Ctrl-W */
            if (pos > 0) {
                int p = pos;
                while (p > 0 && buf[p - 1] == ' ') p--;
                while (p > 0 && buf[p - 1] != ' ') p = utf8_prev_pos(buf, p);
                t_memmove(buf + p, buf + pos, (size_t)(len - pos));
                len -= (pos - p);
                pos = p;
                refresh_line(prompt, plen, buf, len, pos);
            }
        } else if (c == 12) { /* Ctrl-L */
            write_all(1, "\x1b[H\x1b[2J", 7);
            refresh_line(prompt, plen, buf, len, pos);
        } else if (c == 9) { /* Tab */
            handle_tab(prompt, plen, buf, &len, &pos, max_len);
        } else if (c == 27) { /* ESC sequence */
            unsigned char s0 = 0, s1 = 0;
            if (!read_byte(&s0)) continue;
            if (!read_byte(&s1)) continue;
            if (s0 == '[' || s0 == 'O') {
                if (s1 >= '0' && s1 <= '9') {
                    unsigned char s2 = 0;
                    if (!read_byte(&s2)) continue;
                    while (s2 != '~' && !(s2 >= 'A' && s2 <= 'Z') && !(s2 >= 'a' && s2 <= 'z')) {
                        if (!read_byte(&s2)) break;
                    }
                    if (s2 == '~') {
                        if (s1 == '3' && pos < len) {
                            int nxt = utf8_next_pos(buf, len, pos);
                            t_memmove(buf + pos, buf + nxt, (size_t)(len - nxt));
                            len -= (nxt - pos);
                            refresh_line(prompt, plen, buf, len, pos);
                        } else if (s1 == '1' || s1 == '7') {
                            pos = 0;
                            refresh_line(prompt, plen, buf, len, pos);
                        } else if (s1 == '4' || s1 == '8') {
                            pos = len;
                            refresh_line(prompt, plen, buf, len, pos);
                        }
                    } else if (s2 == 'C') {
                        while (pos < len && buf[pos] == ' ') pos++;
                        while (pos < len && buf[pos] != ' ') pos = utf8_next_pos(buf, len, pos);
                        refresh_line(prompt, plen, buf, len, pos);
                    } else if (s2 == 'D') {
                        while (pos > 0 && buf[pos - 1] == ' ') pos--;
                        while (pos > 0 && buf[pos - 1] != ' ') pos = utf8_prev_pos(buf, pos);
                        refresh_line(prompt, plen, buf, len, pos);
                    }
                } else if (s1 == 'A') { /* Up */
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
                } else if (s1 == 'B') { /* Down */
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
                } else if (s1 == 'C') { /* Right */
                    if (pos < len) {
                        pos = utf8_next_pos(buf, len, pos);
                        refresh_line(prompt, plen, buf, len, pos);
                    }
                } else if (s1 == 'D') { /* Left */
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

    tcsetattr(0, TCSADRAIN, &orig);
    if (result > 0 && out_buf) {
        t_memcpy(out_buf, buf, (size_t)result);
    }
    return result;
}

#else /* _WIN32 */

void fhsi_term_init(void) {}
void fhsi_term_save_history(void) {}

int32_t fhsi_term_is_tty(void) {
    return 0;
}

int32_t fhsi_term_readline(const char *prompt, int32_t plen, char *out_buf, int32_t out_cap) {
    (void)prompt; (void)plen; (void)out_buf; (void)out_cap;
    return -1;
}

#endif
