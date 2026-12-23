#include "bk_dpkg.h"
#include "bk_util.h"

#include <ctype.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

void bk_pkg_free(bk_pkg *p) {
    if (!p) return;
    free(p->package); free(p->version); free(p->architecture); free(p->section);
    free(p->priority); free(p->source); free(p->tag); free(p->description); free(p->status);
    memset(p, 0, sizeof(*p));
}

static void set_field(char **dst, const char *val, size_t n) {
    free(*dst);
    *dst = bk_strndup(val, n);
}

static int handle_field(bk_pkg *p, const char *line, size_t len) {
    const char *colon = memchr(line, ':', len);
    if (!colon) return 0;
    size_t klen = (size_t)(colon - line);
    const char *val = colon + 1;
    size_t vlen = len - klen - 1;
    while (vlen > 0 && (*val == ' ' || *val == '\t')) { val++; vlen--; }
    while (vlen > 0 && (val[vlen - 1] == '\r' || val[vlen - 1] == '\n' || val[vlen - 1] == ' ' || val[vlen - 1] == '\t')) vlen--;
    char *key = bk_strndup(line, klen);
    if (!key) return -1;
    if (strcasecmp(key, "Package") == 0) set_field(&p->package, val, vlen);
    else if (strcasecmp(key, "Version") == 0) set_field(&p->version, val, vlen);
    else if (strcasecmp(key, "Architecture") == 0) set_field(&p->architecture, val, vlen);
    else if (strcasecmp(key, "Section") == 0) set_field(&p->section, val, vlen);
    else if (strcasecmp(key, "Priority") == 0) set_field(&p->priority, val, vlen);
    else if (strcasecmp(key, "Source") == 0) set_field(&p->source, val, vlen);
    else if (strcasecmp(key, "Tag") == 0) set_field(&p->tag, val, vlen);
    else if (strcasecmp(key, "Status") == 0) set_field(&p->status, val, vlen);
    else if (strcasecmp(key, "Description") == 0 && !p->description) set_field(&p->description, val, vlen);
    else if (strcasecmp(key, "Essential") == 0) p->essential = (vlen >= 3 && strncasecmp(val, "yes", 3) == 0);
    else if (strcasecmp(key, "Protected") == 0) p->protected_pkg = (vlen >= 3 && strncasecmp(val, "yes", 3) == 0);
    free(key);
    return 0;
}

static void finish_record(bk_pkg *p, bk_pkg_cb cb, void *ctx, int *stop) {
    if (!p->package || !*p->package) return;
    /* Only "install ok installed" is a currently installed package. */
    p->installed = p->status && strstr(p->status, "installed") && strstr(p->status, "install ok installed");
    if (!bk_valid_package_id(p->package)) p->installed = false;
    if (p->installed && cb) {
        if (cb(p, ctx) != 0) *stop = 1;
    }
}

int bk_dpkg_parse(const char *data, size_t len, bk_pkg_cb cb, void *ctx, char **err) {
    if (!data) { bk_set_err(err, "no dpkg status data"); return -1; }
    bk_pkg p;
    memset(&p, 0, sizeof(p));
    int stop = 0;
    size_t i = 0;
    bool in_desc = false;
    while (i < len && !stop) {
        size_t start = i;
        while (i < len && data[i] != '\n') i++;
        size_t end = i;
        if (i < len && data[i] == '\n') i++;
        if (start == end || (end == start + 1 && data[start] == '\r')) {
            finish_record(&p, cb, ctx, &stop);
            bk_pkg_free(&p);
            memset(&p, 0, sizeof(p));
            in_desc = false;
            continue;
        }
        if (data[start] == ' ' || data[start] == '\t') {
            /* Continuation line; only Description needs special handling. */
            if (in_desc && end - start > 1) {
                /* Keep only the first line of the description. */
            }
            continue;
        }
        size_t flen = end - start;
        if (flen > 0 && data[start + flen - 1] == '\r') flen--;
        const char *colon = memchr(data + start, ':', flen);
        in_desc = colon && (size_t)(colon - (data + start)) == 11 && strncasecmp(data + start, "Description", 11) == 0;
        if (handle_field(&p, data + start, flen) != 0) {
            bk_pkg_free(&p);
            bk_set_err(err, "out of memory parsing dpkg status");
            return -1;
        }
    }
    if (!stop) finish_record(&p, cb, ctx, &stop);
    bk_pkg_free(&p);
    return 0;
}

bool bk_pkg_is_bootstrap(const bk_pkg *pkg) {
    if (!pkg || !pkg->package) return true;
    if (pkg->essential || pkg->protected_pkg) return true;
    if (pkg->priority && (strcasecmp(pkg->priority, "required") == 0 ||
                          strcasecmp(pkg->priority, "important") == 0)) return true;
    const char *s = pkg->section ? pkg->section : "";
    if (strcasecmp(s, "base") == 0 || strcasecmp(s, "required") == 0 ||
        strcasecmp(s, "important") == 0 || strcasecmp(s, "system") == 0 ||
        strcasecmp(s, "admin") == 0 || strcasecmp(s, "devel") == 0 ||
        strcasecmp(s, "libs") == 0) return true;
    return false;
}

const char *bk_pkg_role(const bk_pkg *pkg, bool owns_injection_file) {
    if (!pkg) return "other";
    const char *s = pkg->section ? pkg->section : "";
    if (strcasecmp(s, "Themes") == 0) return "theme";
    if (strcasecmp(s, "Widgets") == 0) return "widget";
    if (strcasecmp(s, "Fonts") == 0) return "font";
    if (owns_injection_file) return "tweak";
    if (pkg->tag && (bk_contains_ci(pkg->tag, "role::tweak") || bk_contains_ci(pkg->tag, "tweak"))) return "tweak";
    if (pkg->tag && bk_contains_ci(pkg->tag, "theme")) return "theme";
    if (strcasecmp(s, "Tweaks") == 0 || strcasecmp(s, "Addons") == 0 ||
        strcasecmp(s, "Add-ons") == 0) return "tweak";
    return "other";
}

bool bk_pkg_is_tweak_candidate(const bk_pkg *pkg, bool owns_injection_file) {
    if (!pkg || !pkg->installed) return false;
    if (bk_pkg_is_bootstrap(pkg)) return false;
    if (owns_injection_file) return true;
    const char *section = pkg->section ? pkg->section : "";
    if (strcasecmp(section, "Tweaks") == 0 || strcasecmp(section, "Addons") == 0 ||
        strcasecmp(section, "Add-ons") == 0 || strcasecmp(section, "Themes") == 0 ||
        strcasecmp(section, "Widgets") == 0 || strcasecmp(section, "Fonts") == 0) return true;
    if (pkg->tag && (bk_contains_ci(pkg->tag, "role::tweak") || bk_contains_ci(pkg->tag, "theme"))) return true;
    return false;
}
