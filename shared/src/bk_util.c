#include "bk_util.h"

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

void bk_buf_init(bk_buf *b) {
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
}

void bk_buf_free(bk_buf *b) {
    free(b->data);
    b->data = NULL;
    b->len = b->cap = 0;
}

void bk_buf_clear(bk_buf *b) {
    b->len = 0;
    if (b->data) b->data[0] = '\0';
}

int bk_buf_reserve(bk_buf *b, size_t extra) {
    if (extra > SIZE_MAX - b->len - 1) return -1;
    size_t need = b->len + extra + 1;
    if (need <= b->cap) return 0;
    size_t cap = b->cap ? b->cap : 128;
    while (cap < need) {
        if (cap > SIZE_MAX / 2) { cap = need; break; }
        cap *= 2;
    }
    char *p = realloc(b->data, cap);
    if (!p) return -1;
    b->data = p;
    b->cap = cap;
    if (b->len == 0) p[0] = '\0';
    return 0;
}

int bk_buf_append(bk_buf *b, const void *data, size_t len) {
    if (len == 0) return 0;
    if (bk_buf_reserve(b, len) != 0) return -1;
    memcpy(b->data + b->len, data, len);
    b->len += len;
    b->data[b->len] = '\0';
    return 0;
}

int bk_buf_puts(bk_buf *b, const char *s) {
    return bk_buf_append(b, s, strlen(s));
}

int bk_buf_putc(bk_buf *b, char c) {
    return bk_buf_append(b, &c, 1);
}

int bk_buf_printf(bk_buf *b, const char *fmt, ...) {
    va_list ap, ap2;
    va_start(ap, fmt);
    va_copy(ap2, ap);
    int n = vsnprintf(NULL, 0, fmt, ap);
    va_end(ap);
    if (n < 0) { va_end(ap2); return -1; }
    if (bk_buf_reserve(b, (size_t)n) != 0) { va_end(ap2); return -1; }
    vsnprintf(b->data + b->len, (size_t)n + 1, fmt, ap2);
    va_end(ap2);
    b->len += (size_t)n;
    return 0;
}

char *bk_buf_detach(bk_buf *b) {
    if (!b->data) {
        char *p = strdup("");
        b->len = b->cap = 0;
        return p;
    }
    char *p = b->data;
    b->data = NULL;
    b->len = b->cap = 0;
    return p;
}

char *bk_strdup(const char *s) {
    if (!s) return NULL;
    size_t n = strlen(s) + 1;
    char *p = malloc(n);
    if (p) memcpy(p, s, n);
    return p;
}

char *bk_strndup(const char *s, size_t n) {
    if (!s) return NULL;
    size_t i = 0;
    while (i < n && s[i]) i++;
    char *p = malloc(i + 1);
    if (!p) return NULL;
    memcpy(p, s, i);
    p[i] = '\0';
    return p;
}

char *bk_asprintf(const char *fmt, ...) {
    va_list ap, ap2;
    va_start(ap, fmt);
    va_copy(ap2, ap);
    int n = vsnprintf(NULL, 0, fmt, ap);
    va_end(ap);
    if (n < 0) { va_end(ap2); return NULL; }
    char *p = malloc((size_t)n + 1);
    if (!p) { va_end(ap2); return NULL; }
    vsnprintf(p, (size_t)n + 1, fmt, ap2);
    va_end(ap2);
    return p;
}

void bk_set_err(char **err, const char *fmt, ...) {
    if (!err) return;
    free(*err);
    *err = NULL;
    va_list ap, ap2;
    va_start(ap, fmt);
    va_copy(ap2, ap);
    int n = vsnprintf(NULL, 0, fmt, ap);
    va_end(ap);
    if (n < 0) { va_end(ap2); return; }
    char *p = malloc((size_t)n + 1);
    if (!p) { va_end(ap2); return; }
    vsnprintf(p, (size_t)n + 1, fmt, ap2);
    va_end(ap2);
    *err = p;
}

void bk_trim(char *s) {
    if (!s) return;
    size_t n = strlen(s);
    while (n > 0 && isspace((unsigned char)s[n - 1])) s[--n] = '\0';
    size_t i = 0;
    while (s[i] && isspace((unsigned char)s[i])) i++;
    if (i) memmove(s, s + i, n - i + 1);
}

bool bk_has_prefix(const char *s, const char *prefix) {
    if (!s || !prefix) return false;
    return strncmp(s, prefix, strlen(prefix)) == 0;
}

bool bk_has_suffix(const char *s, const char *suffix) {
    if (!s || !suffix) return false;
    size_t a = strlen(s), b = strlen(suffix);
    return a >= b && memcmp(s + a - b, suffix, b) == 0;
}

bool bk_valid_package_id(const char *s) {
    if (!s || !*s) return false;
    size_t n = strlen(s);
    if (n > 128) return false;
    bool has_alnum = false;
    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)s[i];
        if (!(isalnum(c) || c == '+' || c == '-' || c == '.')) return false;
        if (isalnum(c)) has_alnum = true;
    }
    return has_alnum;
}

bool bk_valid_domain(const char *s) {
    if (!s || !*s) return false;
    size_t n = strlen(s);
    if (n > 200 || s[0] == '.' || s[n - 1] == '.' || strstr(s, "..")) return false;
    size_t label = 0;
    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)s[i];
        if (c == '.') {
            if (label == 0) return false;
            label = 0;
            continue;
        }
        if (!(isalnum(c) || c == '-' || c == '_')) return false;
        if (++label > 63) return false;
    }
    return label > 0;
}

bool bk_contains_ci(const char *haystack, const char *needle) {
    if (!haystack || !needle) return false;
    size_t nl = strlen(needle);
    if (nl == 0) return true;
    for (const char *p = haystack; *p; p++) {
        if (strncasecmp(p, needle, nl) == 0) return true;
    }
    return false;
}

int bk_read_file(const char *path, size_t max_len, char **out, size_t *out_len, char **err) {
    *out = NULL;
    if (out_len) *out_len = 0;
    int fd = open(path, O_RDONLY);
    if (fd < 0) {
        bk_set_err(err, "cannot open %s: %s", path, strerror(errno));
        return -1;
    }
    struct stat st;
    if (fstat(fd, &st) != 0) {
        bk_set_err(err, "cannot stat %s: %s", path, strerror(errno));
        close(fd);
        return -1;
    }
    if (!S_ISREG(st.st_mode)) {
        bk_set_err(err, "%s is not a regular file", path);
        close(fd);
        return -1;
    }
    if (st.st_size < 0 || (uint64_t)st.st_size > max_len) {
        bk_set_err(err, "%s exceeds the size limit", path);
        close(fd);
        return -1;
    }
    size_t cap = (size_t)st.st_size + 1;
    char *buf = malloc(cap);
    if (!buf) {
        bk_set_err(err, "out of memory reading %s", path);
        close(fd);
        return -1;
    }
    size_t len = 0;
    while (len < (size_t)st.st_size) {
        ssize_t n = read(fd, buf + len, (size_t)st.st_size - len);
        if (n < 0) {
            if (errno == EINTR) continue;
            bk_set_err(err, "read failed on %s: %s", path, strerror(errno));
            free(buf);
            close(fd);
            return -1;
        }
        if (n == 0) break;
        len += (size_t)n;
    }
    close(fd);
    if (len > max_len) {
        bk_set_err(err, "%s exceeds the size limit", path);
        free(buf);
        return -1;
    }
    buf[len] = '\0';
    *out = buf;
    if (out_len) *out_len = len;
    return 0;
}

int bk_write_file_atomic(const char *path, const void *data, size_t len, int mode, char **err) {
    char *tmp = bk_asprintf("%s.tmp.%ld", path, (long)getpid());
    if (!tmp) { bk_set_err(err, "out of memory"); return -1; }
    int fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL, mode ? mode : 0600);
    if (fd < 0) {
        bk_set_err(err, "cannot create %s: %s", tmp, strerror(errno));
        free(tmp);
        return -1;
    }
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(fd, (const char *)data + off, len - off);
        if (n < 0) {
            if (errno == EINTR) continue;
            bk_set_err(err, "write failed on %s: %s", tmp, strerror(errno));
            close(fd);
            unlink(tmp);
            free(tmp);
            return -1;
        }
        off += (size_t)n;
    }
    if (fsync(fd) != 0 || close(fd) != 0) {
        bk_set_err(err, "cannot finish %s: %s", tmp, strerror(errno));
        unlink(tmp);
        free(tmp);
        return -1;
    }
    if (chmod(tmp, mode ? (mode_t)mode : 0600) != 0) {
        bk_set_err(err, "cannot chmod %s: %s", tmp, strerror(errno));
        unlink(tmp);
        free(tmp);
        return -1;
    }
    if (rename(tmp, path) != 0) {
        bk_set_err(err, "cannot rename %s: %s", tmp, strerror(errno));
        unlink(tmp);
        free(tmp);
        return -1;
    }
    free(tmp);
    return 0;
}

int bk_mkdir_p(const char *path, int mode, char **err) {
    if (!path || !*path) { bk_set_err(err, "empty path"); return -1; }
    char *tmp = bk_strdup(path);
    if (!tmp) { bk_set_err(err, "out of memory"); return -1; }
    size_t n = strlen(tmp);
    while (n > 1 && tmp[n - 1] == '/') tmp[--n] = '\0';
    for (char *p = tmp + 1; *p; p++) {
        if (*p != '/') continue;
        *p = '\0';
        if (mkdir(tmp, (mode_t)mode) != 0 && errno != EEXIST) {
            bk_set_err(err, "cannot create %s: %s", tmp, strerror(errno));
            free(tmp);
            return -1;
        }
        *p = '/';
    }
    if (mkdir(tmp, (mode_t)mode) != 0 && errno != EEXIST) {
        bk_set_err(err, "cannot create %s: %s", tmp, strerror(errno));
        free(tmp);
        return -1;
    }
    free(tmp);
    return 0;
}

char *bk_path_join(const char *a, const char *b) {
    if (!a) return bk_strdup(b ? b : "");
    if (!b) return bk_strdup(a);
    while (*b == '/') b++;
    if (!*a) return bk_asprintf("/%s", b);
    if (a[strlen(a) - 1] == '/') return bk_asprintf("%s%s", a, b);
    return bk_asprintf("%s/%s", a, b);
}

bool bk_path_is_safe_relative(const char *path) {
    if (!path || !*path || path[0] == '/') return false;
    if (strchr(path, '\\')) return false;
    if (strstr(path, "//")) return false;
    const char *p = path;
    while (*p) {
        const char *slash = strchr(p, '/');
        size_t n = slash ? (size_t)(slash - p) : strlen(p);
        if (n == 0 || (n == 1 && p[0] == '.') || (n == 2 && p[0] == '.' && p[1] == '.')) return false;
        for (size_t i = 0; i < n; i++) {
            unsigned char c = (unsigned char)p[i];
            if (c < 0x20 || c == 0x7f) return false;
        }
        if (!slash) break;
        p = slash + 1;
    }
    return true;
}

/* ---- SHA-256 (FIPS 180-4) ---- */

static const uint32_t K256[64] = {
    0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
    0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
    0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
    0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
    0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
    0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
    0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
    0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
};

static uint32_t rotr32(uint32_t x, unsigned n) { return (x >> n) | (x << (32 - n)); }

static void sha256_block(uint32_t h[8], const unsigned char block[64]) {
    uint32_t w[64];
    for (int i = 0; i < 16; i++) {
        w[i] = ((uint32_t)block[i * 4] << 24) | ((uint32_t)block[i * 4 + 1] << 16) |
               ((uint32_t)block[i * 4 + 2] << 8) | (uint32_t)block[i * 4 + 3];
    }
    for (int i = 16; i < 64; i++) {
        uint32_t s0 = rotr32(w[i - 15], 7) ^ rotr32(w[i - 15], 18) ^ (w[i - 15] >> 3);
        uint32_t s1 = rotr32(w[i - 2], 17) ^ rotr32(w[i - 2], 19) ^ (w[i - 2] >> 10);
        w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }
    uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
    for (int i = 0; i < 64; i++) {
        uint32_t S1 = rotr32(e, 6) ^ rotr32(e, 11) ^ rotr32(e, 25);
        uint32_t ch = (e & f) ^ (~e & g);
        uint32_t t1 = hh + S1 + ch + K256[i] + w[i];
        uint32_t S0 = rotr32(a, 2) ^ rotr32(a, 13) ^ rotr32(a, 22);
        uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
        uint32_t t2 = S0 + maj;
        hh = g; g = f; f = e; e = d + t1; d = c; c = b; b = a; a = t1 + t2;
    }
    h[0] += a; h[1] += b; h[2] += c; h[3] += d; h[4] += e; h[5] += f; h[6] += g; h[7] += hh;
}

void bk_sha256(const void *data, size_t len, uint8_t out[32]) {
    uint32_t h[8] = {0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19};
    const unsigned char *p = data;
    size_t left = len;
    while (left >= 64) {
        sha256_block(h, p);
        p += 64;
        left -= 64;
    }
    unsigned char tail[128];
    memset(tail, 0, sizeof(tail));
    if (left) memcpy(tail, p, left);
    tail[left] = 0x80;
    size_t total = (left < 56) ? 64 : 128;
    uint64_t bits = (uint64_t)len * 8;
    for (int i = 0; i < 8; i++) tail[total - 1 - i] = (unsigned char)(bits >> (8 * i));
    sha256_block(h, tail);
    if (total == 128) sha256_block(h, tail + 64);
    for (int i = 0; i < 8; i++) {
        out[i * 4] = (uint8_t)(h[i] >> 24);
        out[i * 4 + 1] = (uint8_t)(h[i] >> 16);
        out[i * 4 + 2] = (uint8_t)(h[i] >> 8);
        out[i * 4 + 3] = (uint8_t)h[i];
    }
}

void bk_sha256_hex(const void *data, size_t len, char out[65]) {
    static const char hex[] = "0123456789abcdef";
    uint8_t d[32];
    bk_sha256(data, len, d);
    for (int i = 0; i < 32; i++) {
        out[i * 2] = hex[d[i] >> 4];
        out[i * 2 + 1] = hex[d[i] & 0x0f];
    }
    out[64] = '\0';
}

char *bk_now_iso8601(void) {
    time_t t = time(NULL);
    struct tm tm;
    gmtime_r(&t, &tm);
    char buf[32];
    strftime(buf, sizeof(buf), "%Y-%m-%dT%H:%M:%SZ", &tm);
    return bk_strdup(buf);
}

char *bk_make_uuid(void) {
    unsigned char r[16];
    bool ok = false;
    int fd = open("/dev/urandom", O_RDONLY);
    if (fd >= 0) {
        size_t got = 0;
        while (got < sizeof(r)) {
            ssize_t n = read(fd, r + got, sizeof(r) - got);
            if (n <= 0) break;
            got += (size_t)n;
        }
        close(fd);
        ok = got == sizeof(r);
    }
    if (!ok) {
        uint64_t seed = (uint64_t)time(NULL) ^ ((uint64_t)getpid() << 32) ^ (uintptr_t)&r;
        for (int i = 0; i < 16; i++) {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17;
            r[i] = (unsigned char)seed;
        }
    }
    r[6] = (r[6] & 0x0f) | 0x40;
    r[8] = (r[8] & 0x3f) | 0x80;
    return bk_asprintf("%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
                       r[0],r[1],r[2],r[3],r[4],r[5],r[6],r[7],r[8],r[9],r[10],r[11],r[12],r[13],r[14],r[15]);
}
