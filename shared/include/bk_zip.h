#ifndef BK_ZIP_H
#define BK_ZIP_H

#include <stddef.h>
#include <stdint.h>

#define BK_ZIP_MAX_ENTRIES 4096u
#define BK_ZIP_MAX_ENTRY_SIZE (32u * 1024u * 1024u)
#define BK_ZIP_MAX_TOTAL_SIZE (128u * 1024u * 1024u)

typedef struct bk_zip_writer bk_zip_writer;

bk_zip_writer *bk_zip_writer_open(const char *path, char **err);
int bk_zip_writer_add(bk_zip_writer *w, const char *name, const void *data, size_t len, char **err);
int bk_zip_writer_finish(bk_zip_writer *w, char **err);
void bk_zip_writer_free(bk_zip_writer *w);

typedef struct {
    char *name;
    uint32_t crc;
    uint64_t size;
    uint16_t method;
} bk_zip_entry;

typedef struct bk_zip_reader bk_zip_reader;

bk_zip_reader *bk_zip_open(const char *path, char **err);
size_t bk_zip_count(const bk_zip_reader *r);
const bk_zip_entry *bk_zip_entry_at(const bk_zip_reader *r, size_t index);
int bk_zip_find(const bk_zip_reader *r, const char *name);
int bk_zip_read_entry(const bk_zip_reader *r, size_t index, size_t max_len,
                      void **out, size_t *out_len, char **err);
int bk_zip_read(const bk_zip_reader *r, const char *name, size_t max_len,
                void **out, size_t *out_len, char **err);
void bk_zip_close(bk_zip_reader *r);

#endif
