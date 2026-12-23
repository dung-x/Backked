#ifndef BK_ARCHIVE_H
#define BK_ARCHIVE_H

#include "bk_json.h"
#include "bk_util.h"

#define BK_ARCHIVE_MAX_MANIFEST (4u * 1024u * 1024u)

typedef struct {
    const char *name;   /* full archive path, e.g. settings/tweak-prefs/com.foo.plist */
    const void *data;
    size_t len;
} bk_archive_blob;

int bk_archive_write(const char *path, const char *manifest_json,
                     const char *packages_txt, const char *sources_txt,
                     const bk_archive_blob *settings, size_t setting_count,
                     char **err);

typedef struct {
    char *domain;
    char *kind;          /* tweak-prefs | app-group */
    char *group_id;      /* optional */
    char *archive_path;
    char *sha256;
    size_t size;
    char *matched_package;
    bool sensitive;
    bool selected;
} bk_archive_setting;

typedef struct {
    char *name;
    char *version;
    char *architecture;
    char *role;
    char *source;
    bool manual;
    bool selected;
} bk_archive_package;

typedef struct bk_archive bk_archive;

bk_archive *bk_archive_open(const char *path, char **err);
void bk_archive_free(bk_archive *a);

const char *bk_archive_manifest_json(const bk_archive *a);
bk_json *bk_archive_manifest(const bk_archive *a);
const char *bk_archive_string(const bk_archive *a, const char *key);

size_t bk_archive_package_count(const bk_archive *a);
const bk_archive_package *bk_archive_package_at(const bk_archive *a, size_t index);
size_t bk_archive_setting_count(const bk_archive *a);
const bk_archive_setting *bk_archive_setting_at(const bk_archive *a, size_t index);

int bk_archive_read_entry(const bk_archive *a, const char *name, size_t max_len,
                          void **out, size_t *out_len, char **err);
char *bk_archive_packages_text(const bk_archive *a, char **err);
char *bk_archive_sources_text(const bk_archive *a, char **err);

#endif
