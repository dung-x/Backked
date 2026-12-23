#ifndef BK_JSON_H
#define BK_JSON_H

#include <stdbool.h>
#include <stddef.h>

#include "bk_util.h"

typedef enum {
    BK_JSON_NULL = 0,
    BK_JSON_BOOL,
    BK_JSON_NUMBER,
    BK_JSON_STRING,
    BK_JSON_ARRAY,
    BK_JSON_OBJECT
} bk_json_type;

typedef struct bk_json bk_json;

bk_json *bk_json_parse(const char *text, size_t len, char **err);
void bk_json_free(bk_json *j);
bk_json_type bk_json_typeof(const bk_json *j);
bool bk_json_is_null(const bk_json *j);
const char *bk_json_string(const bk_json *j);
double bk_json_number(const bk_json *j, double fallback);
bool bk_json_bool(const bk_json *j, bool fallback);
size_t bk_json_array_len(const bk_json *j);
bk_json *bk_json_array_get(const bk_json *j, size_t index);
bk_json *bk_json_object_get(const bk_json *j, const char *key);
size_t bk_json_object_len(const bk_json *j);
const char *bk_json_object_key_at(const bk_json *j, size_t index);
bk_json *bk_json_object_value_at(const bk_json *j, size_t index);
bool bk_json_get_bool(const bk_json *obj, const char *key, bool fallback);
const char *bk_json_get_string(const bk_json *obj, const char *key);
long long bk_json_get_int(const bk_json *obj, const char *key, long long fallback);


/* Escapes a string (without surrounding quotes). */
int bk_json_escape(bk_buf *b, const char *s);

#endif
