#ifndef BK_SOURCES_H
#define BK_SOURCES_H

#include "bk_util.h"

typedef struct {
    char *type;
    char *options;   /* content inside [], or NULL */
    char *uri;
    char *suite;
    char **components;
    size_t component_count;
} bk_source;

typedef struct {
    bk_source *items;
    size_t len;
    size_t cap;
} bk_source_list;

void bk_source_clear(bk_source *s);
void bk_source_list_free(bk_source_list *list);
int bk_sources_parse(const char *text, size_t len, bk_source_list *out, char **err);
int bk_sources_serialize(const bk_source_list *list, bk_buf *out);
bool bk_source_equal(const bk_source *a, const bk_source *b);
bool bk_source_is_safe(const bk_source *s);
char *bk_source_to_string(const bk_source *s);

#endif
