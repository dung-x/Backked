#include "bk_json.h"

#include <ctype.h>
#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct bk_json {
    bk_json_type type;
    union {
        bool boolean;
        double number;
        char *string;
        struct { bk_json **items; size_t len, cap; } array;
        struct { char **keys; bk_json **values; size_t len, cap; } object;
    } u;
};

typedef struct {
    const char *p;
    const char *end;
    int depth;
    char **err;
} parser;

static bk_json *new_node(bk_json_type type) {
    bk_json *j = calloc(1, sizeof(*j));
    if (j) j->type = type;
    return j;
}

void bk_json_free(bk_json *j) {
    if (!j) return;
    if (j->type == BK_JSON_STRING) free(j->u.string);
    else if (j->type == BK_JSON_ARRAY) {
        for (size_t i = 0; i < j->u.array.len; i++) bk_json_free(j->u.array.items[i]);
        free(j->u.array.items);
    } else if (j->type == BK_JSON_OBJECT) {
        for (size_t i = 0; i < j->u.object.len; i++) {
            free(j->u.object.keys[i]);
            bk_json_free(j->u.object.values[i]);
        }
        free(j->u.object.keys);
        free(j->u.object.values);
    }
    free(j);
}

static void skip_ws(parser *ps) {
    while (ps->p < ps->end && (*ps->p == ' ' || *ps->p == '\t' || *ps->p == '\r' || *ps->p == '\n')) ps->p++;
}

static int fail(parser *ps, const char *msg) {
    if (ps->err && !*ps->err) bk_set_err(ps->err, "invalid JSON at offset %ld: %s", (long)(ps->p - (ps->end - 0)), msg);
    return -1;
}

static int hexval(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static int parse_hex4(parser *ps, unsigned *out) {
    if (ps->end - ps->p < 4) return -1;
    unsigned v = 0;
    for (int i = 0; i < 4; i++) {
        int h = hexval(ps->p[i]);
        if (h < 0) return -1;
        v = (v << 4) | (unsigned)h;
    }
    ps->p += 4;
    *out = v;
    return 0;
}

static int append_utf8(bk_buf *b, unsigned cp) {
    char t[4];
    if (cp < 0x80) return bk_buf_putc(b, (char)cp);
    if (cp < 0x800) {
        t[0] = (char)(0xc0 | (cp >> 6));
        t[1] = (char)(0x80 | (cp & 0x3f));
        return bk_buf_append(b, t, 2);
    }
    if (cp < 0x10000) {
        if (cp >= 0xd800 && cp <= 0xdfff) return -1;
        t[0] = (char)(0xe0 | (cp >> 12));
        t[1] = (char)(0x80 | ((cp >> 6) & 0x3f));
        t[2] = (char)(0x80 | (cp & 0x3f));
        return bk_buf_append(b, t, 3);
    }
    if (cp <= 0x10ffff) {
        t[0] = (char)(0xf0 | (cp >> 18));
        t[1] = (char)(0x80 | ((cp >> 12) & 0x3f));
        t[2] = (char)(0x80 | ((cp >> 6) & 0x3f));
        t[3] = (char)(0x80 | (cp & 0x3f));
        return bk_buf_append(b, t, 4);
    }
    return -1;
}

static char *parse_string_raw(parser *ps) {
    if (ps->p >= ps->end || *ps->p != '"') { fail(ps, "expected string"); return NULL; }
    ps->p++;
    bk_buf b;
    bk_buf_init(&b);
    while (ps->p < ps->end) {
        unsigned char c = (unsigned char)*ps->p++;
        if (c == '"') {
            if (!b.data) return bk_strdup("");
            return bk_buf_detach(&b);
        }
        if (c < 0x20) { bk_buf_free(&b); fail(ps, "control character in string"); return NULL; }
        if (c != '\\') {
            if (bk_buf_putc(&b, (char)c) != 0) goto oom;
            continue;
        }
        if (ps->p >= ps->end) { bk_buf_free(&b); fail(ps, "unterminated escape"); return NULL; }
        char e = *ps->p++;
        switch (e) {
            case '"': case '\\': case '/': if (bk_buf_putc(&b, e) != 0) goto oom; break;
            case 'b': if (bk_buf_putc(&b, '\b') != 0) goto oom; break;
            case 'f': if (bk_buf_putc(&b, '\f') != 0) goto oom; break;
            case 'n': if (bk_buf_putc(&b, '\n') != 0) goto oom; break;
            case 'r': if (bk_buf_putc(&b, '\r') != 0) goto oom; break;
            case 't': if (bk_buf_putc(&b, '\t') != 0) goto oom; break;
            case 'u': {
                unsigned cp;
                if (parse_hex4(ps, &cp) != 0) { bk_buf_free(&b); fail(ps, "bad unicode escape"); return NULL; }
                if (cp >= 0xd800 && cp <= 0xdbff) {
                    if (ps->end - ps->p < 2 || ps->p[0] != '\\' || ps->p[1] != 'u') {
                        bk_buf_free(&b); fail(ps, "unpaired surrogate"); return NULL;
                    }
                    ps->p += 2;
                    unsigned lo;
                    if (parse_hex4(ps, &lo) != 0 || lo < 0xdc00 || lo > 0xdfff) {
                        bk_buf_free(&b); fail(ps, "unpaired surrogate"); return NULL;
                    }
                    cp = 0x10000 + ((cp - 0xd800) << 10) + (lo - 0xdc00);
                }
                if (append_utf8(&b, cp) != 0) { bk_buf_free(&b); fail(ps, "invalid unicode escape"); return NULL; }
                break;
            }
            default: bk_buf_free(&b); fail(ps, "invalid escape"); return NULL;
        }
    }
    bk_buf_free(&b);
    fail(ps, "unterminated string");
    return NULL;
oom:
    bk_buf_free(&b);
    fail(ps, "out of memory");
    return NULL;
}

static bk_json *parse_value(parser *ps);

static bk_json *parse_array(parser *ps) {
    ps->p++;
    bk_json *arr = new_node(BK_JSON_ARRAY);
    if (!arr) { fail(ps, "out of memory"); return NULL; }
    skip_ws(ps);
    if (ps->p < ps->end && *ps->p == ']') { ps->p++; return arr; }
    for (;;) {
        bk_json *v = parse_value(ps);
        if (!v) { bk_json_free(arr); return NULL; }
        if (arr->u.array.len == arr->u.array.cap) {
            size_t cap = arr->u.array.cap ? arr->u.array.cap * 2 : 8;
            bk_json **ni = realloc(arr->u.array.items, cap * sizeof(*ni));
            if (!ni) { bk_json_free(v); bk_json_free(arr); fail(ps, "out of memory"); return NULL; }
            arr->u.array.items = ni;
            arr->u.array.cap = cap;
        }
        arr->u.array.items[arr->u.array.len++] = v;
        skip_ws(ps);
        if (ps->p >= ps->end) { bk_json_free(arr); fail(ps, "unterminated array"); return NULL; }
        if (*ps->p == ',') { ps->p++; skip_ws(ps); continue; }
        if (*ps->p == ']') { ps->p++; return arr; }
        bk_json_free(arr); fail(ps, "expected ',' or ']'"); return NULL;
    }
}

static bk_json *parse_object(parser *ps) {
    ps->p++;
    bk_json *obj = new_node(BK_JSON_OBJECT);
    if (!obj) { fail(ps, "out of memory"); return NULL; }
    skip_ws(ps);
    if (ps->p < ps->end && *ps->p == '}') { ps->p++; return obj; }
    for (;;) {
        skip_ws(ps);
        char *key = parse_string_raw(ps);
        if (!key) { bk_json_free(obj); return NULL; }
        skip_ws(ps);
        if (ps->p >= ps->end || *ps->p != ':') { free(key); bk_json_free(obj); fail(ps, "expected ':'"); return NULL; }
        ps->p++;
        bk_json *v = parse_value(ps);
        if (!v) { free(key); bk_json_free(obj); return NULL; }
        for (size_t i = 0; i < obj->u.object.len; i++) {
            if (strcmp(obj->u.object.keys[i], key) == 0) {
                free(key);
                bk_json_free(v);
                bk_json_free(obj);
                fail(ps, "duplicate object key");
                return NULL;
            }
        }
        if (obj->u.object.len == obj->u.object.cap) {
            size_t cap = obj->u.object.cap ? obj->u.object.cap * 2 : 8;
            char **nk = realloc(obj->u.object.keys, cap * sizeof(*nk));
            if (!nk) { free(key); bk_json_free(v); bk_json_free(obj); fail(ps, "out of memory"); return NULL; }
            obj->u.object.keys = nk;
            bk_json **nv = realloc(obj->u.object.values, cap * sizeof(*nv));
            if (!nv) { free(key); bk_json_free(v); bk_json_free(obj); fail(ps, "out of memory"); return NULL; }
            obj->u.object.values = nv;
            obj->u.object.cap = cap;
        }
        obj->u.object.keys[obj->u.object.len] = key;
        obj->u.object.values[obj->u.object.len] = v;
        obj->u.object.len++;
        skip_ws(ps);
        if (ps->p >= ps->end) { bk_json_free(obj); fail(ps, "unterminated object"); return NULL; }
        if (*ps->p == ',') { ps->p++; skip_ws(ps); continue; }
        if (*ps->p == '}') { ps->p++; return obj; }
        bk_json_free(obj); fail(ps, "expected ',' or '}'"); return NULL;
    }
}

static bk_json *parse_value(parser *ps) {
    skip_ws(ps);
    if (ps->p >= ps->end) { fail(ps, "unexpected end of input"); return NULL; }
    if (++ps->depth > 48) { fail(ps, "JSON nesting is too deep"); return NULL; }
    bk_json *result = NULL;
    char c = *ps->p;
    if (c == '{') result = parse_object(ps);
    else if (c == '[') result = parse_array(ps);
    else if (c == '"') {
        char *s = parse_string_raw(ps);
        if (s) {
            result = new_node(BK_JSON_STRING);
            if (!result) { free(s); fail(ps, "out of memory"); }
            else result->u.string = s;
        }
    } else if (c == 't' && (size_t)(ps->end - ps->p) >= 4 && memcmp(ps->p, "true", 4) == 0) {
        ps->p += 4;
        result = new_node(BK_JSON_BOOL);
        if (result) result->u.boolean = true;
    } else if (c == 'f' && (size_t)(ps->end - ps->p) >= 5 && memcmp(ps->p, "false", 5) == 0) {
        ps->p += 5;
        result = new_node(BK_JSON_BOOL);
        if (result) result->u.boolean = false;
    } else if (c == 'n' && (size_t)(ps->end - ps->p) >= 4 && memcmp(ps->p, "null", 4) == 0) {
        ps->p += 4;
        result = new_node(BK_JSON_NULL);
    } else if (c == '-' || (c >= '0' && c <= '9')) {
        const char *start = ps->p;
        if (*ps->p == '-') ps->p++;
        if (ps->p >= ps->end || !isdigit((unsigned char)*ps->p)) { fail(ps, "invalid number"); ps->depth--; return NULL; }
        if (*ps->p == '0') ps->p++;
        else while (ps->p < ps->end && isdigit((unsigned char)*ps->p)) ps->p++;
        if (ps->p < ps->end && *ps->p == '.') {
            ps->p++;
            if (ps->p >= ps->end || !isdigit((unsigned char)*ps->p)) { fail(ps, "invalid number"); ps->depth--; return NULL; }
            while (ps->p < ps->end && isdigit((unsigned char)*ps->p)) ps->p++;
        }
        if (ps->p < ps->end && (*ps->p == 'e' || *ps->p == 'E')) {
            ps->p++;
            if (ps->p < ps->end && (*ps->p == '+' || *ps->p == '-')) ps->p++;
            if (ps->p >= ps->end || !isdigit((unsigned char)*ps->p)) { fail(ps, "invalid number"); ps->depth--; return NULL; }
            while (ps->p < ps->end && isdigit((unsigned char)*ps->p)) ps->p++;
        }
        size_t n = (size_t)(ps->p - start);
        if (n > 64) { fail(ps, "number too long"); ps->depth--; return NULL; }
        char tmp[80];
        memcpy(tmp, start, n);
        tmp[n] = '\0';
        errno = 0;
        char *endp = NULL;
        double d = strtod(tmp, &endp);
        if (errno == ERANGE || !isfinite(d)) { fail(ps, "number out of range"); ps->depth--; return NULL; }
        result = new_node(BK_JSON_NUMBER);
        if (result) result->u.number = d;
    } else {
        fail(ps, "unexpected character");
    }
    ps->depth--;
    if (!result) return NULL;
    return result;
}

bk_json *bk_json_parse(const char *text, size_t len, char **err) {
    if (!text) { bk_set_err(err, "no JSON input"); return NULL; }
    char *local_err = NULL;
    parser ps = { text, text + len, 0, &local_err };
    bk_json *v = parse_value(&ps);
    if (v) {
        skip_ws(&ps);
        if (ps.p != ps.end) {
            bk_json_free(v);
            v = NULL;
            bk_set_err(&local_err, "trailing data after JSON value");
        }
    }
    if (!v && local_err) {
        if (err) { free(*err); *err = local_err; }
        else free(local_err);
    }
    return v;
}

bk_json_type bk_json_typeof(const bk_json *j) { return j ? j->type : BK_JSON_NULL; }
bool bk_json_is_null(const bk_json *j) { return !j || j->type == BK_JSON_NULL; }
const char *bk_json_string(const bk_json *j) { return (j && j->type == BK_JSON_STRING) ? j->u.string : NULL; }
double bk_json_number(const bk_json *j, double fallback) { return (j && j->type == BK_JSON_NUMBER) ? j->u.number : fallback; }
bool bk_json_bool(const bk_json *j, bool fallback) { return (j && j->type == BK_JSON_BOOL) ? j->u.boolean : fallback; }
size_t bk_json_array_len(const bk_json *j) { return (j && j->type == BK_JSON_ARRAY) ? j->u.array.len : 0; }
bk_json *bk_json_array_get(const bk_json *j, size_t index) {
    if (!j || j->type != BK_JSON_ARRAY || index >= j->u.array.len) return NULL;
    return j->u.array.items[index];
}
bk_json *bk_json_object_get(const bk_json *j, const char *key) {
    if (!j || j->type != BK_JSON_OBJECT || !key) return NULL;
    for (size_t i = 0; i < j->u.object.len; i++) {
        if (strcmp(j->u.object.keys[i], key) == 0) return j->u.object.values[i];
    }
    return NULL;
}
size_t bk_json_object_len(const bk_json *j) { return (j && j->type == BK_JSON_OBJECT) ? j->u.object.len : 0; }
const char *bk_json_object_key_at(const bk_json *j, size_t index) {
    if (!j || j->type != BK_JSON_OBJECT || index >= j->u.object.len) return NULL;
    return j->u.object.keys[index];
}
bk_json *bk_json_object_value_at(const bk_json *j, size_t index) {
    if (!j || j->type != BK_JSON_OBJECT || index >= j->u.object.len) return NULL;
    return j->u.object.values[index];
}
bool bk_json_get_bool(const bk_json *obj, const char *key, bool fallback) {
    return bk_json_bool(bk_json_object_get(obj, key), fallback);
}
const char *bk_json_get_string(const bk_json *obj, const char *key) {
    return bk_json_string(bk_json_object_get(obj, key));
}
long long bk_json_get_int(const bk_json *obj, const char *key, long long fallback) {
    bk_json *v = bk_json_object_get(obj, key);
    if (!v || v->type != BK_JSON_NUMBER) return fallback;
    double d = v->u.number;
    if (d < -9007199254740992.0 || d > 9007199254740992.0) return fallback;
    return (long long)d;
}

int bk_json_escape(bk_buf *b, const char *s) {
    if (!s) s = "";
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
        switch (*p) {
            case '"': if (bk_buf_puts(b, "\\\"") != 0) return -1; break;
            case '\\': if (bk_buf_puts(b, "\\\\") != 0) return -1; break;
            case '\b': if (bk_buf_puts(b, "\\b") != 0) return -1; break;
            case '\f': if (bk_buf_puts(b, "\\f") != 0) return -1; break;
            case '\n': if (bk_buf_puts(b, "\\n") != 0) return -1; break;
            case '\r': if (bk_buf_puts(b, "\\r") != 0) return -1; break;
            case '\t': if (bk_buf_puts(b, "\\t") != 0) return -1; break;
            default:
                if (*p < 0x20) { if (bk_buf_printf(b, "\\u%04x", *p) != 0) return -1; }
                else if (bk_buf_putc(b, (char)*p) != 0) return -1;
        }
    }
    return 0;
}
