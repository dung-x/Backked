#include "bk_zip.h"
#include "bk_util.h"

#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static uint32_t crc_table[256];
static int crc_ready = 0;

static void crc_init(void) {
    if (crc_ready) return;
    for (uint32_t i = 0; i < 256; i++) {
        uint32_t c = i;
        for (int k = 0; k < 8; k++) c = (c & 1) ? (0xedb88320u ^ (c >> 1)) : (c >> 1);
        crc_table[i] = c;
    }
    crc_ready = 1;
}

static uint32_t crc32_buf(const void *data, size_t len) {
    crc_init();
    uint32_t c = 0xffffffffu;
    const unsigned char *p = data;
    for (size_t i = 0; i < len; i++) c = crc_table[(c ^ p[i]) & 0xff] ^ (c >> 8);
    return c ^ 0xffffffffu;
}

static uint16_t rd16(const unsigned char *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static uint32_t rd32(const unsigned char *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static void wr16(unsigned char *p, uint16_t v) { p[0] = (unsigned char)v; p[1] = (unsigned char)(v >> 8); }
static void wr32(unsigned char *p, uint32_t v) {
    p[0] = (unsigned char)v; p[1] = (unsigned char)(v >> 8);
    p[2] = (unsigned char)(v >> 16); p[3] = (unsigned char)(v >> 24);
}

static int write_full(int fd, const void *buf, size_t len) {
    const char *p = buf;
    while (len > 0) {
        ssize_t n = write(fd, p, len);
        if (n < 0) { if (errno == EINTR) continue; return -1; }
        p += n;
        len -= (size_t)n;
    }
    return 0;
}

static int read_full(int fd, void *buf, size_t len, off_t off) {
    char *p = buf;
    size_t done = 0;
    while (done < len) {
        ssize_t n = pread(fd, p + done, len - done, off + (off_t)done);
        if (n < 0) { if (errno == EINTR) continue; return -1; }
        if (n == 0) return -1;
        done += (size_t)n;
    }
    return 0;
}

struct bk_zip_writer {
    int fd;
    char *path;
    void *names_blob;
    size_t names_len;
    void *central;
    size_t central_len;
    size_t central_cap;
    size_t count;
    uint64_t offset;
    int failed;
    int finished;
};

static int w_append(bk_zip_writer *w, const void *p, size_t n) {
    if (n > w->central_cap - w->central_len) {
        size_t cap = w->central_cap ? w->central_cap : 1024;
        while (cap - w->central_len < n) cap *= 2;
        void *np = realloc(w->central, cap);
        if (!np) return -1;
        w->central = np;
        w->central_cap = cap;
    }
    memcpy((char *)w->central + w->central_len, p, n);
    w->central_len += n;
    return 0;
}

bk_zip_writer *bk_zip_writer_open(const char *path, char **err) {
    int fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0600);
    if (fd < 0) {
        bk_set_err(err, "cannot create archive %s: %s", path, strerror(errno));
        return NULL;
    }
    bk_zip_writer *w = calloc(1, sizeof(*w));
    if (!w) { close(fd); unlink(path); bk_set_err(err, "out of memory"); return NULL; }
    w->fd = fd;
    w->path = bk_strdup(path);
    return w;
}

int bk_zip_writer_add(bk_zip_writer *w, const char *name, const void *data, size_t len, char **err) {
    if (!w || w->failed || w->finished) return -1;
    if (!bk_path_is_safe_relative(name) || strlen(name) > 512) {
        bk_set_err(err, "unsafe archive entry name");
        w->failed = 1;
        return -1;
    }
    if (w->count >= BK_ZIP_MAX_ENTRIES || len > BK_ZIP_MAX_ENTRY_SIZE ||
        w->offset + len > 0xffffff00ull) {
        bk_set_err(err, "archive limits exceeded");
        w->failed = 1;
        return -1;
    }
    size_t nlen = strlen(name);
    /* Reject duplicate names. */
    size_t scan = 0;
    while (scan < w->names_len) {
        size_t l = (unsigned char)((const char *)w->names_blob)[scan];
        if (l == nlen && scan + 1 + l <= w->names_len &&
            memcmp((const char *)w->names_blob + scan + 1, name, l) == 0) {
            bk_set_err(err, "duplicate archive entry %s", name);
            w->failed = 1;
            return -1;
        }
        scan += 1 + l;
    }
    if (nlen > 255) {
        bk_set_err(err, "archive entry name is too long");
        w->failed = 1;
        return -1;
    }
    size_t need_names = w->names_len + 1 + nlen;
    void *nn = realloc(w->names_blob, need_names);
    if (!nn) { bk_set_err(err, "out of memory"); w->failed = 1; return -1; }
    w->names_blob = nn;
    ((char *)w->names_blob)[w->names_len] = (char)nlen;
    memcpy((char *)w->names_blob + w->names_len + 1, name, nlen);
    w->names_len = need_names;

    uint32_t crc = crc32_buf(data, len);
    uint32_t lh_off = (uint32_t)w->offset;
    unsigned char lh[30];
    memset(lh, 0, sizeof(lh));
    wr32(lh, 0x04034b50u);
    wr16(lh + 4, 20);
    wr16(lh + 6, 0x0800);
    wr16(lh + 8, 0);
    wr16(lh + 10, 0);
    wr16(lh + 12, 0x0021);
    wr32(lh + 14, crc);
    wr32(lh + 18, (uint32_t)len);
    wr32(lh + 22, (uint32_t)len);
    wr16(lh + 26, (uint16_t)nlen);
    wr16(lh + 28, 0);
    if (write_full(w->fd, lh, sizeof(lh)) != 0 ||
        write_full(w->fd, name, nlen) != 0 ||
        (len && write_full(w->fd, data, len) != 0)) {
        bk_set_err(err, "archive write failed: %s", strerror(errno));
        w->failed = 1;
        return -1;
    }
    unsigned char ch[46];
    memset(ch, 0, sizeof(ch));
    wr32(ch, 0x02014b50u);
    wr16(ch + 4, 0x031e); /* UNIX, version 3.0 */
    wr16(ch + 6, 20);
    wr16(ch + 8, 0x0800);
    wr16(ch + 10, 0);
    wr16(ch + 12, 0);
    wr16(ch + 14, 0x0021);
    wr32(ch + 16, crc);
    wr32(ch + 20, (uint32_t)len);
    wr32(ch + 24, (uint32_t)len);
    wr16(ch + 28, (uint16_t)nlen);
    wr16(ch + 30, 0);
    wr16(ch + 32, 0);
    wr16(ch + 34, 0);
    wr16(ch + 36, 0);
    wr32(ch + 38, 0100600u << 16);
    wr32(ch + 42, lh_off);
    if (w_append(w, ch, sizeof(ch)) != 0 || w_append(w, name, nlen) != 0) {
        bk_set_err(err, "out of memory");
        w->failed = 1;
        return -1;
    }
    w->offset += sizeof(lh) + len + nlen;
    w->count++;
    return 0;
}

int bk_zip_writer_finish(bk_zip_writer *w, char **err) {
    if (!w || w->failed || w->finished) return -1;
    if (w->count > 0xffff || w->central_len > 0xffffffffu || w->offset > 0xffffff00ull) {
        bk_set_err(err, "archive too large");
        w->failed = 1;
        return -1;
    }
    uint32_t cd_off = (uint32_t)w->offset;
    if (w->central_len && write_full(w->fd, w->central, w->central_len) != 0) {
        bk_set_err(err, "archive write failed: %s", strerror(errno));
        w->failed = 1;
        return -1;
    }
    unsigned char eocd[22];
    memset(eocd, 0, sizeof(eocd));
    wr32(eocd, 0x06054b50u);
    wr16(eocd + 4, 0);
    wr16(eocd + 6, 0);
    wr16(eocd + 8, (uint16_t)w->count);
    wr16(eocd + 10, (uint16_t)w->count);
    wr32(eocd + 12, (uint32_t)w->central_len);
    wr32(eocd + 16, cd_off);
    wr16(eocd + 20, 0);
    if (write_full(w->fd, eocd, sizeof(eocd)) != 0 || fsync(w->fd) != 0) {
        bk_set_err(err, "archive finish failed: %s", strerror(errno));
        w->failed = 1;
        return -1;
    }
    w->finished = 1;
    return 0;
}

void bk_zip_writer_free(bk_zip_writer *w) {
    if (!w) return;
    if (w->fd >= 0) close(w->fd);
    if (w && !w->finished && w->path) unlink(w->path);
    free(w->path);
    free(w->names_blob);
    free(w->central);
    free(w);
}

struct bk_zip_reader {
    int fd;
    off_t file_size;
    bk_zip_entry *entries;
    uint32_t *local_offsets;
    size_t count;
    uint64_t total_uncompressed;
};

static int name_valid(const unsigned char *p, size_t n) {
    if (n == 0 || n > 511 || memchr(p, 0, n)) return 0;
    char *s = bk_strndup((const char *)p, n);
    if (!s) return 0;
    int ok = bk_path_is_safe_relative(s) && !bk_has_suffix(s, "/");
    free(s);
    return ok;
}

bk_zip_reader *bk_zip_open(const char *path, char **err) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) {
        bk_set_err(err, "cannot open archive %s: %s", path, strerror(errno));
        return NULL;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 22 || st.st_size > (off_t)BK_ZIP_MAX_TOTAL_SIZE + 64 * 1024 * 1024) {
        bk_set_err(err, "invalid or oversized archive");
        close(fd);
        return NULL;
    }
    size_t tail_len = (size_t)(st.st_size < 65557 ? st.st_size : 65557);
    unsigned char *tail = malloc(tail_len);
    if (!tail || read_full(fd, tail, tail_len, st.st_size - (off_t)tail_len) != 0) {
        free(tail); close(fd); bk_set_err(err, "cannot read archive directory"); return NULL;
    }
    ssize_t eocd_pos = -1;
    for (ssize_t i = (ssize_t)tail_len - 22; i >= 0; i--) {
        if (rd32(tail + i) == 0x06054b50u && i + 22 + rd16(tail + i + 20) == (ssize_t)tail_len) {
            eocd_pos = i;
            break;
        }
    }
    if (eocd_pos < 0) {
        free(tail); close(fd); bk_set_err(err, "archive end record not found"); return NULL;
    }
    const unsigned char *e = tail + eocd_pos;
    uint16_t disk = rd16(e + 4), cd_disk = rd16(e + 6), n_disk = rd16(e + 8), n_total = rd16(e + 10);
    uint32_t cd_size = rd32(e + 12), cd_off = rd32(e + 16);
    if (disk || cd_disk || n_disk != n_total || n_total == 0xffff || cd_size == 0xffffffffu || cd_off == 0xffffffffu) {
        free(tail); close(fd); bk_set_err(err, "multi-disk and ZIP64 archives are not supported"); return NULL;
    }
    if (n_total == 0 || n_total > BK_ZIP_MAX_ENTRIES) {
        free(tail); close(fd); bk_set_err(err, "archive entry count is out of range"); return NULL;
    }
    off_t cd_end = (off_t)cd_off + (off_t)cd_size;
    if (cd_end > st.st_size - (off_t)(tail_len - (size_t)eocd_pos)) {
        free(tail); close(fd); bk_set_err(err, "archive directory is out of bounds"); return NULL;
    }
    unsigned char *cd = malloc(cd_size ? cd_size : 1);
    if (!cd || (cd_size && read_full(fd, cd, cd_size, cd_off) != 0)) {
        free(cd); free(tail); close(fd); bk_set_err(err, "cannot read archive directory"); return NULL;
    }
    bk_zip_reader *r = calloc(1, sizeof(*r));
    if (!r) { free(cd); free(tail); close(fd); bk_set_err(err, "out of memory"); return NULL; }
    r->fd = fd;
    r->file_size = st.st_size;
    r->entries = calloc(n_total, sizeof(*r->entries));
    r->local_offsets = calloc(n_total, sizeof(*r->local_offsets));
    if (!r->entries || !r->local_offsets) {
        free(cd); free(tail); bk_zip_close(r); bk_set_err(err, "out of memory"); return NULL;
    }
    size_t pos = 0;
    for (uint32_t i = 0; i < n_total; i++) {
        if (pos + 46 > cd_size || rd32(cd + pos) != 0x02014b50u) {
            free(cd); free(tail); bk_zip_close(r); bk_set_err(err, "corrupt archive directory"); return NULL;
        }
        const unsigned char *c = cd + pos;
        uint16_t made_by = rd16(c + 4), flags = rd16(c + 8), method = rd16(c + 10);
        uint32_t csize = rd32(c + 20), usize = rd32(c + 24);
        uint16_t nlen = rd16(c + 28), elen = rd16(c + 30), clen = rd16(c + 32);
        uint32_t ext_attr = rd32(c + 38), loff = rd32(c + 42);
        if (pos + 46 + nlen + elen + clen > cd_size) {
            free(cd); free(tail); bk_zip_close(r); bk_set_err(err, "corrupt archive directory"); return NULL;
        }
        uint32_t unix_mode = (made_by >> 8) == 3 ? (ext_attr >> 16) : 0;
        if (flags & 0x0009u) { free(cd); free(tail); bk_zip_close(r); bk_set_err(err, "encrypted archives are not supported"); return NULL; }
        if (method != 0 || csize != usize || csize == 0xffffffffu || usize > BK_ZIP_MAX_ENTRY_SIZE) {
            free(cd); free(tail); bk_zip_close(r); bk_set_err(err, "entry %u uses unsupported compression or size", i); return NULL;
        }
        if ((unix_mode & 0170000) == 0120000) {
            free(cd); free(tail); bk_zip_close(r); bk_set_err(err, "archive contains a symbolic link"); return NULL;
        }
        if (!name_valid(c + 46, nlen)) {
            free(cd); free(tail); bk_zip_close(r); bk_set_err(err, "archive contains an unsafe entry name"); return NULL;
        }
        for (uint32_t j = 0; j < i; j++) {
            if (strlen(r->entries[j].name) == nlen && memcmp(r->entries[j].name, c + 46, nlen) == 0) {
                free(cd); free(tail); bk_zip_close(r); bk_set_err(err, "archive contains duplicate entries"); return NULL;
            }
        }
        if ((uint64_t)loff + 30 + nlen > (uint64_t)cd_off) {
            free(cd); free(tail); bk_zip_close(r); bk_set_err(err, "archive entry is out of bounds"); return NULL;
        }
        r->entries[i].name = bk_strndup((const char *)c + 46, nlen);
        r->entries[i].crc = rd32(c + 16);
        r->entries[i].size = usize;
        r->entries[i].method = method;
        r->local_offsets[i] = loff;
        r->total_uncompressed += usize;
        r->count++;
        pos += 46 + nlen + elen + clen;
    }
    if (pos != cd_size || r->total_uncompressed > BK_ZIP_MAX_TOTAL_SIZE) {
        free(cd); free(tail); bk_zip_close(r);
        bk_set_err(err, pos != cd_size ? "corrupt archive directory" : "archive expands beyond the safety limit");
        return NULL;
    }
    for (size_t i = 0; i < r->count; i++) {
        unsigned char lh[30];
        uint32_t loff = r->local_offsets[i];
        if (read_full(fd, lh, sizeof(lh), loff) != 0 || rd32(lh) != 0x04034b50u ||
            rd32(lh + 18) != (uint32_t)r->entries[i].size || rd32(lh + 22) != (uint32_t)r->entries[i].size) {
            free(cd); free(tail); bk_zip_close(r); bk_set_err(err, "corrupt archive entry header"); return NULL;
        }
        size_t nlen = rd16(lh + 26), elen = rd16(lh + 28);
        unsigned char *name = malloc(nlen ? nlen : 1);
        int bad = !name || read_full(fd, name, nlen, loff + 30) != 0 ||
                  strlen(r->entries[i].name) != nlen || memcmp(name, r->entries[i].name, nlen) != 0 ||
                  (uint64_t)loff + 30 + nlen + elen + r->entries[i].size > (uint64_t)cd_off;
        free(name);
        if (bad) {
            char *msg = NULL;
            bk_set_err(&msg, "archive entry header mismatch for %s (loff=%u nlen=%zu elen=%zu size=%llu)", r->entries[i].name, loff, nlen, elen, (unsigned long long)r->entries[i].size);
            free(cd); free(tail); bk_zip_close(r);
            if (err) { free(*err); *err = msg; } else free(msg);
            return NULL;
        }
    }
    free(cd);
    free(tail);
    return r;
}

size_t bk_zip_count(const bk_zip_reader *r) { return r ? r->count : 0; }

const bk_zip_entry *bk_zip_entry_at(const bk_zip_reader *r, size_t index) {
    if (!r || index >= r->count) return NULL;
    return &r->entries[index];
}

int bk_zip_find(const bk_zip_reader *r, const char *name) {
    if (!r || !name) return -1;
    for (size_t i = 0; i < r->count; i++) {
        if (strcmp(r->entries[i].name, name) == 0) return (int)i;
    }
    return -1;
}

int bk_zip_read_entry(const bk_zip_reader *r, size_t index, size_t max_len,
                      void **out, size_t *out_len, char **err) {
    *out = NULL;
    if (out_len) *out_len = 0;
    if (!r || index >= r->count) { bk_set_err(err, "archive entry does not exist"); return -1; }
    const bk_zip_entry *e = &r->entries[index];
    if (e->size > max_len) { bk_set_err(err, "archive entry exceeds the size limit"); return -1; }
    uint32_t loff = r->local_offsets[index];
    unsigned char lh[30];
    if (read_full(r->fd, lh, sizeof(lh), loff) != 0) { bk_set_err(err, "cannot read archive entry"); return -1; }
    size_t nlen = rd16(lh + 26), elen = rd16(lh + 28);
    unsigned char *buf = malloc((size_t)e->size + 1);
    if (!buf) { bk_set_err(err, "out of memory"); return -1; }
    off_t data_off = (off_t)loff + 30 + (off_t)nlen + (off_t)elen;
    if ((e->size && read_full(r->fd, buf, (size_t)e->size, data_off) != 0)) {
        free(buf); bk_set_err(err, "cannot read archive entry data"); return -1;
    }
    buf[e->size] = '\0';
    if (crc32_buf(buf, (size_t)e->size) != e->crc) {
        free(buf); bk_set_err(err, "archive entry checksum mismatch for %s", e->name); return -1;
    }
    *out = buf;
    if (out_len) *out_len = (size_t)e->size;
    return 0;
}

int bk_zip_read(const bk_zip_reader *r, const char *name, size_t max_len,
                void **out, size_t *out_len, char **err) {
    int idx = bk_zip_find(r, name);
    if (idx < 0) { bk_set_err(err, "archive entry %s is missing", name); return -1; }
    return bk_zip_read_entry(r, (size_t)idx, max_len, out, out_len, err);
}

void bk_zip_close(bk_zip_reader *r) {
    if (!r) return;
    if (r->fd >= 0) close(r->fd);
    for (size_t i = 0; i < r->count; i++) free(r->entries[i].name);
    free(r->entries);
    free(r->local_offsets);
    free(r);
}
