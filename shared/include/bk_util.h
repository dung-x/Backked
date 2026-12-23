#ifndef BK_UTIL_H
#define BK_UTIL_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#define BK_FORMAT_VERSION 1

typedef struct {
    char *data;
    size_t len;
    size_t cap;
} bk_buf;

void bk_buf_init(bk_buf *b);
void bk_buf_free(bk_buf *b);
void bk_buf_clear(bk_buf *b);
int bk_buf_reserve(bk_buf *b, size_t extra);
int bk_buf_append(bk_buf *b, const void *data, size_t len);
int bk_buf_puts(bk_buf *b, const char *s);
int bk_buf_putc(bk_buf *b, char c);
int bk_buf_printf(bk_buf *b, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
char *bk_buf_detach(bk_buf *b);

char *bk_strdup(const char *s);
char *bk_strndup(const char *s, size_t n);
char *bk_asprintf(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
void bk_set_err(char **err, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
void bk_trim(char *s);
bool bk_has_prefix(const char *s, const char *prefix);
bool bk_has_suffix(const char *s, const char *suffix);
bool bk_valid_package_id(const char *s);
bool bk_valid_domain(const char *s);
bool bk_contains_ci(const char *haystack, const char *needle);

/* Files are always read with an explicit maximum size. */
int bk_read_file(const char *path, size_t max_len, char **out, size_t *out_len, char **err);
int bk_write_file_atomic(const char *path, const void *data, size_t len, int mode, char **err);
int bk_mkdir_p(const char *path, int mode, char **err);
char *bk_path_join(const char *a, const char *b);
bool bk_path_is_safe_relative(const char *path);

/* SHA-256 */
void bk_sha256(const void *data, size_t len, uint8_t out[32]);
void bk_sha256_hex(const void *data, size_t len, char out[65]);

/* Time helpers: caller frees the returned string. */
char *bk_now_iso8601(void);
char *bk_make_uuid(void);

#endif
