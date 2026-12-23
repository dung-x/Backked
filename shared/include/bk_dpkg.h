#ifndef BK_DPKG_H
#define BK_DPKG_H

#include <stdbool.h>
#include <stddef.h>

typedef struct {
    char *package;
    char *version;
    char *architecture;
    char *section;
    char *priority;
    char *source;
    char *tag;
    char *description;
    char *status;
    bool essential;
    bool protected_pkg;
    bool installed;
} bk_pkg;

typedef int (*bk_pkg_cb)(const bk_pkg *pkg, void *ctx);
void bk_pkg_free(bk_pkg *pkg);
int bk_dpkg_parse(const char *data, size_t len, bk_pkg_cb cb, void *ctx, char **err);
bool bk_pkg_is_bootstrap(const bk_pkg *pkg);
bool bk_pkg_is_tweak_candidate(const bk_pkg *pkg, bool owns_injection_file);
const char *bk_pkg_role(const bk_pkg *pkg, bool owns_injection_file);

#endif
