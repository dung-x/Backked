#define _POSIX_C_SOURCE 200809L

#include "bk_sources.h"

#include <ctype.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

void bk_source_clear(bk_source *s) {
    if (!s) return;
    free(s->type); free(s->options); free(s->uri); free(s->suite);
    for (size_t i = 0; i < s->component_count; i++) free(s->components[i]);
    free(s->components);
    memset(s, 0, sizeof(*s));
}

void bk_source_list_free(bk_source_list *list) {
    if (!list) return;
    for (size_t i = 0; i < list->len; i++) bk_source_clear(&list->items[i]);
    free(list->items);
    list->items = NULL;
    list->len = list->cap = 0;
}

bool bk_source_is_safe(const bk_source *s) {
    if (!s || !s->uri || !s->suite || !s->type) return false;
    if (strcmp(s->type, "deb") != 0) return false;
    if (!(bk_has_prefix(s->uri, "http://") || bk_has_prefix(s->uri, "https://") || bk_has_prefix(s->uri, "file:/"))) return false;
    if (strlen(s->uri) > 1024 || strlen(s->suite) > 256) return false;
    for (const char *p = s->uri; *p; p++) if ((unsigned char)*p <= 0x20 || *p == '[' || *p == ']' || *p == '"' || *p == '\'' || *p == '\\') return false;
    for (const char *p = s->suite; *p; p++) if ((unsigned char)*p <= 0x20 || !(isalnum((unsigned char)*p) || strchr("-._/:+", *p))) return false;
    if (s->options) {
        for (const char *p = s->options; *p; p++) {
            if (*p == '\n' || *p == '\r' || *p == ']' || *p == '[' || *p == '\\' || *p == '"' || *p == '\'') return false;
        }
    }
    for (size_t i = 0; i < s->component_count; i++) {
        const char *c = s->components[i];
        if (!c || !*c || strlen(c) > 128) return false;
        for (const char *p = c; *p; p++) if (!(isalnum((unsigned char)*p) || strchr("-._+", *p))) return false;
    }
    return true;
}

static bool equal_cstr(const char *a, const char *b) {
    if (!a && !b) return true;
    if (!a || !b) return false;
    return strcmp(a, b) == 0;
}

bool bk_source_equal(const bk_source *a, const bk_source *b) {
    if (!equal_cstr(a->type, b->type) || !equal_cstr(a->options, b->options) ||
        !equal_cstr(a->uri, b->uri) || !equal_cstr(a->suite, b->suite) ||
        a->component_count != b->component_count) return false;
    for (size_t i = 0; i < a->component_count; i++) {
        if (strcmp(a->components[i], b->components[i]) != 0) return false;
    }
    return true;
}

char *bk_source_to_string(const bk_source *s) {
    bk_buf b;
    bk_buf_init(&b);
    bk_buf_printf(&b, "%s", s->type ? s->type : "deb");
    if (s->options && *s->options) bk_buf_printf(&b, " [%s]", s->options);
    bk_buf_printf(&b, " %s %s", s->uri ? s->uri : "", s->suite ? s->suite : "");
    for (size_t i = 0; i < s->component_count; i++) bk_buf_printf(&b, " %s", s->components[i]);
    bk_buf_putc(&b, '\n');
    return bk_buf_detach(&b);
}

static int append_component(bk_source *s, const char *tok, char **err) {
    if (!*tok) return 0;
    if (strlen(tok) > 128) { bk_set_err(err, "source component is too long"); return -1; }
    for (const char *p = tok; *p; p++) {
        if (!(isalnum((unsigned char)*p) || strchr("-._+", *p))) {
            bk_set_err(err, "invalid source component '%s'", tok);
            return -1;
        }
    }
    char **nc = realloc(s->components, (s->component_count + 1) * sizeof(*nc));
    if (!nc) { bk_set_err(err, "out of memory"); return -1; }
    s->components = nc;
    s->components[s->component_count] = bk_strdup(tok);
    if (!s->components[s->component_count]) { bk_set_err(err, "out of memory"); return -1; }
    s->component_count++;
    return 0;
}

static int add_unique(bk_source_list *list, bk_source *s, char **err) {
    if (!bk_source_is_safe(s)) {
        bk_set_err(err, "unsafe or malformed APT source");
        bk_source_clear(s);
        return -1;
    }
    for (size_t i = 0; i < list->len; i++) {
        if (bk_source_equal(&list->items[i], s)) {
            bk_source_clear(s);
            return 0;
        }
    }
    if (list->len == list->cap) {
        size_t cap = list->cap ? list->cap * 2 : 8;
        bk_source *ni = realloc(list->items, cap * sizeof(*ni));
        if (!ni) { bk_source_clear(s); bk_set_err(err, "out of memory"); return -1; }
        list->items = ni;
        list->cap = cap;
    }
    list->items[list->len++] = *s;
    memset(s, 0, sizeof(*s));
    return 0;
}

/* Split a copy of text in place; returns next token or NULL. */
static char *next_token(char **cursor) {
    char *p = *cursor;
    while (*p && isspace((unsigned char)*p)) p++;
    if (!*p) { *cursor = p; return NULL; }
    char *start = p;
    while (*p && !isspace((unsigned char)*p)) p++;
    if (*p) *p++ = '\0';
    *cursor = p;
    return start;
}

static int parse_one_line(char *line, bk_source_list *out, char **err) {
    char *cur = line;
    char *type = next_token(&cur);
    if (!type) return 0;
    if (strcmp(type, "deb-src") == 0) return 0;
    if (strcmp(type, "deb") != 0) { bk_set_err(err, "unsupported source type '%s'", type); return -1; }
    bk_source s;
    memset(&s, 0, sizeof(s));
    s.type = bk_strdup("deb");
    if (!s.type) { bk_set_err(err, "out of memory"); return -1; }
    char *p = cur;
    while (*p && isspace((unsigned char)*p)) p++;
    if (*p == '[') {
        char *end = strchr(p + 1, ']');
        if (!end) { bk_set_err(err, "unterminated source options"); bk_source_clear(&s); return -1; }
        char *opt = bk_strndup(p + 1, (size_t)(end - p - 1));
        if (!opt) { bk_source_clear(&s); bk_set_err(err, "out of memory"); return -1; }
        bk_trim(opt);
        s.options = opt;
        cur = end + 1;
    }
    char *uri = next_token(&cur);
    char *suite = next_token(&cur);
    if (!uri || !suite) { bk_set_err(err, "source line is missing a URI or suite"); bk_source_clear(&s); return -1; }
    s.uri = bk_strdup(uri);
    s.suite = bk_strdup(suite);
    if (!s.uri || !s.suite) { bk_set_err(err, "out of memory"); bk_source_clear(&s); return -1; }
    char *tok;
    while ((tok = next_token(&cur)) != NULL) {
        if (append_component(&s, tok, err) != 0) { bk_source_clear(&s); return -1; }
    }
    return add_unique(out, &s, err);
}

typedef struct {
    char *types, *uris, *suites, *components, *architectures, *trusted, *signed_by, *enabled;
} stanza;

static void stanza_clear(stanza *st) {
    free(st->types); free(st->uris); free(st->suites); free(st->components);
    free(st->architectures); free(st->trusted); free(st->signed_by); free(st->enabled);
    memset(st, 0, sizeof(*st));
}

static int append_text(char **dst, const char *line) {
    if (!*dst) { *dst = bk_strdup(line); return *dst ? 0 : -1; }
    char *n = bk_asprintf("%s %s", *dst, line);
    if (!n) return -1;
    free(*dst);
    *dst = n;
    return 0;
}

static int finish_stanza(stanza *st, bk_source_list *out, char **err) {
    if (!st->types && !st->uris && !st->suites) { stanza_clear(st); return 0; }
    if (st->enabled && strcasecmp(st->enabled, "no") == 0) { stanza_clear(st); return 0; }
    if (!st->uris || !st->suites) {
        bk_set_err(err, "deb822 stanza is missing URIs or Suites");
        stanza_clear(st);
        return -1;
    }
    bool has_deb = false;
    if (st->types) {
        char *copy = bk_strdup(st->types), *save = NULL;
        for (char *t = strtok_r(copy, " \t\r\n", &save); t; t = strtok_r(NULL, " \t\r\n", &save)) {
            if (strcmp(t, "deb") == 0) has_deb = true;
        }
        free(copy);
    }
    if (!has_deb) { stanza_clear(st); return 0; }

    bk_buf opts;
    bk_buf_init(&opts);
    if (st->architectures) bk_buf_printf(&opts, "arch=%s", st->architectures);
    if (st->trusted) {
        if (opts.len) bk_buf_putc(&opts, ' ');
        bk_buf_printf(&opts, "trusted=%s", st->trusted);
    }
    if (st->signed_by) {
        if (opts.len) bk_buf_putc(&opts, ' ');
        bk_buf_printf(&opts, "signed-by=%s", st->signed_by);
    }

    int rc = 0;
    char *uris = bk_strdup(st->uris), *suites = bk_strdup(st->suites);
    if (!uris || !suites) { bk_set_err(err, "out of memory"); rc = -1; }
    char *usave = NULL;
    for (char *u = uris ? strtok_r(uris, " \t\r\n", &usave) : NULL; u && rc == 0; u = strtok_r(NULL, " \t\r\n", &usave)) {
        char *ssave = NULL;
        char *suites_copy = bk_strdup(suites);
        if (!suites_copy) { bk_set_err(err, "out of memory"); rc = -1; break; }
        for (char *su = strtok_r(suites_copy, " \t\r\n", &ssave); su && rc == 0; su = strtok_r(NULL, " \t\r\n", &ssave)) {
            bk_source s;
            memset(&s, 0, sizeof(s));
            s.type = bk_strdup("deb");
            s.uri = bk_strdup(u);
            s.suite = bk_strdup(su);
            if (opts.len) s.options = bk_strdup(opts.data);
            if (!s.type || !s.uri || !s.suite || (opts.len && !s.options)) { bk_source_clear(&s); bk_set_err(err, "out of memory"); rc = -1; break; }
            if (st->components) {
                char *ccopy = bk_strdup(st->components), *csave = NULL;
                for (char *c = strtok_r(ccopy, " \t\r\n", &csave); c && rc == 0; c = strtok_r(NULL, " \t\r\n", &csave)) {
                    if (append_component(&s, c, err) != 0) rc = -1;
                }
                free(ccopy);
            }
            if (rc == 0) rc = add_unique(out, &s, err);
            else bk_source_clear(&s);
        }
        free(suites_copy);
    }
    free(uris); free(suites);
    bk_buf_free(&opts);
    stanza_clear(st);
    return rc;
}

/* Returns 1 if the field was consumed, 0 if not a deb822 field. */
static int stanza_field(stanza *st, const char *line) {
    const char *colon = strchr(line, ':');
    if (!colon) return 0;
    size_t klen = (size_t)(colon - line);
    const char *val = colon + 1;
    while (*val && isspace((unsigned char)*val)) val++;
    char key[64];
    if (klen >= sizeof(key)) return 0;
    memcpy(key, line, klen); key[klen] = '\0';
    char *copy = bk_strdup(val);
    if (!copy) return 0;
    bk_trim(copy);
    bool known = true;
    char **target = NULL;
    if (strcasecmp(key, "Types") == 0) target = &st->types;
    else if (strcasecmp(key, "URIs") == 0) target = &st->uris;
    else if (strcasecmp(key, "Suites") == 0) target = &st->suites;
    else if (strcasecmp(key, "Components") == 0) target = &st->components;
    else if (strcasecmp(key, "Architectures") == 0) target = &st->architectures;
    else if (strcasecmp(key, "Trusted") == 0) target = &st->trusted;
    else if (strcasecmp(key, "Signed-By") == 0) target = &st->signed_by;
    else if (strcasecmp(key, "Enabled") == 0) target = &st->enabled;
    else known = false;
    if (known) {
        free(*target);
        *target = copy;
        copy = NULL;
    }
    free(copy);
    return known ? 1 : 0;
}

int bk_sources_parse(const char *text, size_t len, bk_source_list *out, char **err) {
    if (!out) return -1;
    memset(out, 0, sizeof(*out));
    if (!text) return 0;
    char *copy = bk_strndup(text, len);
    if (!copy) { bk_set_err(err, "out of memory"); return -1; }
    bool looks_deb822 = strstr(copy, "\nTypes:") != NULL || bk_has_prefix(copy, "Types:") ||
                        strstr(copy, "\nURIs:") != NULL || bk_has_prefix(copy, "URIs:");
    int rc = 0;
    char *save = NULL;
    if (looks_deb822) {
        stanza st;
        memset(&st, 0, sizeof(st));
        char *pending_key = NULL;
        char *pending_val = NULL;
        char *cursor = copy;
        while (rc == 0) {
            char *line = cursor;
            char *nl = strchr(cursor, '\n');
            if (nl) { *nl = '\0'; cursor = nl + 1; }
            else cursor = NULL;
            size_t n = strlen(line);
            if (n && line[n - 1] == '\r') line[--n] = '\0';
            if (n == 0) {
                if (pending_key) {
                    char *combined = bk_asprintf("%s: %s", pending_key, pending_val ? pending_val : "");
                    if (!combined) { bk_set_err(err, "out of memory"); rc = -1; }
                    else if (stanza_field(&st, combined) < 0) { bk_set_err(err, "out of memory"); rc = -1; }
                    free(combined); free(pending_key); free(pending_val);
                    pending_key = pending_val = NULL;
                }
                if (rc == 0 && (st.types || st.uris || st.suites)) rc = finish_stanza(&st, out, err);
                if (!cursor) break;
                continue;
            }
            if (line[0] == '#') { if (!cursor) break; continue; }
            if (line[0] == ' ' || line[0] == '\t') {
                if (pending_key) {
                    char *trimmed = bk_strdup(line);
                    if (!trimmed) { rc = -1; break; }
                    bk_trim(trimmed);
                    if (append_text(&pending_val, trimmed) != 0) rc = -1;
                    free(trimmed);
                }
                if (!cursor) { /* final continuation line: fall through to flush */ }
                else continue;
            }
            if (pending_key) {
                char *combined = bk_asprintf("%s: %s", pending_key, pending_val ? pending_val : "");
                if (!combined) { bk_set_err(err, "out of memory"); rc = -1; }
                else if (stanza_field(&st, combined) < 0) { bk_set_err(err, "out of memory"); rc = -1; }
                free(combined); free(pending_key); free(pending_val);
                pending_key = pending_val = NULL;
            }
            if (rc != 0 || !cursor) { if (!cursor) break; }
            const char *colon = strchr(line, ':');
            if (colon) {
                size_t klen = (size_t)(colon - line);
                const char *v = colon + 1;
                while (*v && isspace((unsigned char)*v)) v++;
                pending_key = bk_strndup(line, klen);
                pending_val = bk_strdup(v);
                if (!pending_key || !pending_val) { rc = -1; break; }
            }
            if (!cursor) break;
        }
        if (rc == 0 && (pending_key || st.types || st.uris || st.suites)) {
            if (pending_key) {
                char *combined = bk_asprintf("%s: %s", pending_key, pending_val ? pending_val : "");
                if (!combined) { bk_set_err(err, "out of memory"); rc = -1; }
                else if (stanza_field(&st, combined) < 0) { bk_set_err(err, "out of memory"); rc = -1; }
                free(combined);
            }
            if (rc == 0) rc = finish_stanza(&st, out, err);
        }
        free(pending_key); free(pending_val);
        stanza_clear(&st);
    } else {
        for (char *line = strtok_r(copy, "\n", &save); line && rc == 0; line = strtok_r(NULL, "\n", &save)) {
            bk_trim(line);
            if (!*line || *line == '#') continue;
            /* Strip trailing comments only when preceded by whitespace (URIs may contain # rarely). */
            char *hash = strstr(line, " #");
            if (hash) *hash = '\0';
            bk_trim(line);
            rc = parse_one_line(line, out, err);
        }
    }
    free(copy);
    if (rc != 0) bk_source_list_free(out);
    return rc;
}

int bk_sources_serialize(const bk_source_list *list, bk_buf *out) {
    if (!list || !out) return -1;
    for (size_t i = 0; i < list->len; i++) {
        if (!bk_source_is_safe(&list->items[i])) return -1;
        char *s = bk_source_to_string(&list->items[i]);
        if (!s) return -1;
        int rc = bk_buf_puts(out, s);
        free(s);
        if (rc != 0) return -1;
    }
    return 0;
}
