#include "bk_archive.h"
#include "bk_dpkg.h"
#include "bk_sources.h"
#include "bk_zip.h"

#include <ctype.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

struct bk_archive {
    char *manifest_json;
    bk_json *manifest;
    bk_archive_package *packages;
    size_t package_count;
    bk_archive_setting *settings;
    size_t setting_count;
    bk_zip_reader *zip;
};

static bool hex64(const char *s) {
    if (!s || strlen(s) != 64) return false;
    for (size_t i = 0; i < 64; i++) if (!isxdigit((unsigned char)s[i])) return false;
    return true;
}

static int add_cksum_entry(bk_buf *b, bool *first, const char *name, const void *data, size_t len) {
    char hex[65];
    bk_sha256_hex(data, len, hex);
    if (!*first && bk_buf_putc(b, ',') != 0) return -1;
    *first = false;
    if (bk_buf_puts(b, "\"") != 0 || bk_json_escape(b, name) != 0 ||
        bk_buf_puts(b, "\":\"") != 0 || bk_buf_puts(b, hex) != 0 || bk_buf_puts(b, "\"") != 0) return -1;
    return 0;
}

static int validate_setting_path(const char *kind, const char *group, const char *domain, const char *path) {
    if (!kind || !path || !domain) return 0;
    char *expected;
    if (strcmp(kind, "tweak-prefs") == 0) {
        expected = bk_asprintf("settings/tweak-prefs/%s.plist", domain);
    } else if (strcmp(kind, "app-group") == 0) {
        if (!group || !*group) return 0;
        expected = bk_asprintf("settings/app-groups/%s/%s.plist", group, domain);
    } else {
        return 0;
    }
    int ok = expected && strcmp(expected, path) == 0 && bk_path_is_safe_relative(path);
    free(expected);
    return ok;
}

int bk_archive_write(const char *path, const char *manifest_json,
                     const char *packages_txt, const char *sources_txt,
                     const bk_archive_blob *settings, size_t setting_count,
                     char **err) {
    if (!path || !manifest_json || !packages_txt || !sources_txt || setting_count > BK_ZIP_MAX_ENTRIES) {
        bk_set_err(err, "invalid archive arguments");
        return -1;
    }
    bk_buf checksums;
    bk_buf_init(&checksums);
    bk_buf_puts(&checksums, "{\"algorithm\":\"sha256\",\"files\":{");
    bool first = true;
    if (add_cksum_entry(&checksums, &first, "manifest.json", manifest_json, strlen(manifest_json)) != 0 ||
        add_cksum_entry(&checksums, &first, "packages.txt", packages_txt, strlen(packages_txt)) != 0 ||
        add_cksum_entry(&checksums, &first, "sources.txt", sources_txt, strlen(sources_txt)) != 0) {
        bk_buf_free(&checksums);
        bk_set_err(err, "out of memory");
        return -1;
    }
    for (size_t i = 0; i < setting_count; i++) {
        if (!settings[i].name || !bk_has_prefix(settings[i].name, "settings/")) {
            bk_buf_free(&checksums);
            bk_set_err(err, "invalid settings blob name");
            return -1;
        }
        if (add_cksum_entry(&checksums, &first, settings[i].name, settings[i].data, settings[i].len) != 0) {
            bk_buf_free(&checksums);
            bk_set_err(err, "out of memory");
            return -1;
        }
    }
    bk_buf_puts(&checksums, "}}");
    char *cksum = bk_buf_detach(&checksums);

    bk_zip_writer *w = bk_zip_writer_open(path, err);
    if (!w) { free(cksum); return -1; }
    int rc = 0;
    if (bk_zip_writer_add(w, "manifest.json", manifest_json, strlen(manifest_json), err) != 0 ||
        bk_zip_writer_add(w, "packages.txt", packages_txt, strlen(packages_txt), err) != 0 ||
        bk_zip_writer_add(w, "sources.txt", sources_txt, strlen(sources_txt), err) != 0) rc = -1;
    for (size_t i = 0; rc == 0 && i < setting_count; i++) {
        rc = bk_zip_writer_add(w, settings[i].name, settings[i].data, settings[i].len, err);
    }
    if (rc == 0) rc = bk_zip_writer_add(w, "checksums.json", cksum, strlen(cksum), err);
    if (rc == 0) rc = bk_zip_writer_finish(w, err);
    bk_zip_writer_free(w);
    free(cksum);
    if (rc == 0) {
        bk_archive *a = bk_archive_open(path, err);
        if (!a) rc = -1;
        else bk_archive_free(a);
    }
    if (rc != 0) unlink(path);
    return rc;
}

static void free_packages(bk_archive_package *p, size_t n) {
    for (size_t i = 0; i < n; i++) {
        free(p[i].name); free(p[i].version); free(p[i].architecture);
        free(p[i].role); free(p[i].source);
    }
    free(p);
}

static void free_settings(bk_archive_setting *s, size_t n) {
    for (size_t i = 0; i < n; i++) {
        free(s[i].domain); free(s[i].kind); free(s[i].group_id);
        free(s[i].archive_path); free(s[i].sha256); free(s[i].matched_package);
    }
    free(s);
}

void bk_archive_free(bk_archive *a) {
    if (!a) return;
    free(a->manifest_json);
    bk_json_free(a->manifest);
    free_packages(a->packages, a->package_count);
    free_settings(a->settings, a->setting_count);
    bk_zip_close(a->zip);
    free(a);
}

static char *dup_optional_string(const bk_json *obj, const char *key) {
    bk_json *v = bk_json_object_get(obj, key);
    if (!v || bk_json_is_null(v)) return NULL;
    const char *s = bk_json_string(v);
    return s ? bk_strdup(s) : NULL;
}

static int validate_text_hashes(bk_archive *a, const bk_zip_reader *zip, char **err) {
    size_t clen = 0;
    void *cdata = NULL;
    char *e = NULL;
    if (bk_zip_read(zip, "checksums.json", 1024 * 1024, &cdata, &clen, &e) != 0) {
        bk_set_err(err, "checksums.json: %s", e ? e : "unreadable");
        free(e);
        return -1;
    }
    bk_json *cj = bk_json_parse(cdata, clen, &e);
    free(cdata);
    if (!cj) { bk_set_err(err, "checksums.json: %s", e ? e : "invalid"); free(e); return -1; }
    bk_json *files = bk_json_object_get(cj, "files");
    bk_json *alg = bk_json_object_get(cj, "algorithm");
    if (!files || bk_json_typeof(files) != BK_JSON_OBJECT || !bk_json_string(alg) || strcmp(bk_json_string(alg), "sha256") != 0) {
        bk_json_free(cj);
        bk_set_err(err, "checksums.json has an unsupported format");
        return -1;
    }
    const char *names[] = { "manifest.json", "packages.txt", "sources.txt" };
    const void *datas[] = { a->manifest_json, NULL, NULL };
    size_t lens[] = { strlen(a->manifest_json), 0, 0 };
    void *pdata = NULL, *sdata = NULL;
    size_t plen = 0, slen = 0;
    int rc = 0;
    if (bk_zip_read(zip, "packages.txt", 4 * 1024 * 1024, &pdata, &plen, &e) != 0 ||
        bk_zip_read(zip, "sources.txt", 4 * 1024 * 1024, &sdata, &slen, &e) != 0) {
        bk_set_err(err, "text manifest unreadable: %s", e ? e : "error");
        free(e); free(pdata); free(sdata); bk_json_free(cj);
        return -1;
    }
    datas[1] = pdata; lens[1] = plen;
    datas[2] = sdata; lens[2] = slen;
    for (int i = 0; i < 3 && rc == 0; i++) {
        const char *want = bk_json_string(bk_json_object_get(files, names[i]));
        char got[65];
        bk_sha256_hex(datas[i], lens[i], got);
        if (!hex64(want) || strcasecmp(want, got) != 0) {
            bk_set_err(err, "checksum mismatch for %s", names[i]);
            rc = -1;
        }
    }
    free(pdata); free(sdata); bk_json_free(cj);
    return rc;
}

bk_archive *bk_archive_open(const char *path, char **err) {
    char *local_err = NULL;
    bk_archive *a = calloc(1, sizeof(*a));
    if (!a) { bk_set_err(err, "out of memory"); return NULL; }
    a->zip = bk_zip_open(path, &local_err);
    if (!a->zip) { bk_set_err(err, "%s", local_err ? local_err : "cannot open archive"); free(local_err); free(a); return NULL; }

    size_t mlen = 0;
    void *mdata = NULL;
    if (bk_zip_read(a->zip, "manifest.json", BK_ARCHIVE_MAX_MANIFEST, &mdata, &mlen, &local_err) != 0) {
        bk_set_err(err, "manifest.json: %s", local_err ? local_err : "missing");
        free(local_err);
        bk_archive_free(a);
        return NULL;
    }
    a->manifest_json = mdata;
    a->manifest = bk_json_parse(a->manifest_json, mlen, &local_err);
    if (!a->manifest || bk_json_typeof(a->manifest) != BK_JSON_OBJECT) {
        bk_set_err(err, "manifest.json: %s", local_err ? local_err : "root must be an object");
        free(local_err);
        bk_archive_free(a);
        return NULL;
    }
    bk_json *fmt = bk_json_object_get(a->manifest, "format");
    if (!fmt || bk_json_typeof(fmt) != BK_JSON_NUMBER || (long long)bk_json_number(fmt, 0) != BK_FORMAT_VERSION) {
        bk_set_err(err, "unsupported backup format");
        bk_archive_free(a);
        return NULL;
    }
    const char *id = bk_json_get_string(a->manifest, "id");
    const char *created = bk_json_get_string(a->manifest, "createdAt");
    if (!id || !*id || strlen(id) > 128 || !created || !*created) {
        bk_set_err(err, "manifest.json is missing an id or creation time");
        bk_archive_free(a);
        return NULL;
    }
    const char *optional_strings[] = {
        "label", "ios", "layout", "arch", "packageManager",
        "iosVersion", "jailbreak", "architecture"
    };
    for (size_t i = 0; i < sizeof(optional_strings) / sizeof(optional_strings[0]); i++) {
        bk_json *v = bk_json_object_get(a->manifest, optional_strings[i]);
        if (v && !bk_json_is_null(v) && bk_json_typeof(v) != BK_JSON_STRING) {
            bk_set_err(err, "manifest field %s must be a string", optional_strings[i]);
            bk_archive_free(a);
            return NULL;
        }
    }
    const char *layout = bk_json_get_string(a->manifest, "layout");
    if (layout && strcmp(layout, "rootful") != 0 && strcmp(layout, "rootless") != 0 &&
        strcmp(layout, "roothide") != 0) {
        bk_set_err(err, "manifest has an unsupported jailbreak layout");
        bk_archive_free(a);
        return NULL;
    }

    bk_json *pkgs = bk_json_object_get(a->manifest, "packages");
    bk_json *srcs = bk_json_object_get(a->manifest, "sources");
    bk_json *sets = bk_json_object_get(a->manifest, "settings");
    if (!pkgs || bk_json_typeof(pkgs) != BK_JSON_ARRAY || !srcs || bk_json_typeof(srcs) != BK_JSON_ARRAY ||
        !sets || bk_json_typeof(sets) != BK_JSON_ARRAY) {
        bk_set_err(err, "manifest arrays must include packages, sources and settings");
        bk_archive_free(a);
        return NULL;
    }

    size_t pcount = bk_json_array_len(pkgs);
    if (pcount > BK_ZIP_MAX_ENTRIES) { bk_set_err(err, "too many packages"); bk_archive_free(a); return NULL; }
    a->packages = calloc(pcount ? pcount : 1, sizeof(*a->packages));
    if (!a->packages) { bk_set_err(err, "out of memory"); bk_archive_free(a); return NULL; }
    for (size_t i = 0; i < pcount; i++) {
        bk_json *p = bk_json_array_get(pkgs, i);
        const char *name = bk_json_get_string(p, "id");
        const char *ver = bk_json_get_string(p, "version");
        if (bk_json_typeof(p) != BK_JSON_OBJECT || !bk_valid_package_id(name) || !ver || !*ver || strlen(ver) > 128) {
            bk_set_err(err, "invalid package entry at index %zu", i);
            bk_archive_free(a);
            return NULL;
        }
        for (size_t j = 0; j < i; j++) {
            if (strcmp(a->packages[j].name, name) == 0) {
                bk_set_err(err, "duplicate package %s in manifest", name);
                bk_archive_free(a);
                return NULL;
            }
        }
        bk_archive_package *ap = &a->packages[i];
        ap->name = bk_strdup(name);
        ap->version = bk_strdup(ver);
        ap->architecture = dup_optional_string(p, "architecture");
        ap->role = dup_optional_string(p, "role");
        ap->source = dup_optional_string(p, "source");
        ap->manual = bk_json_get_bool(p, "manual", true);
        ap->selected = bk_json_get_bool(p, "selected", true);
        if (!ap->name || !ap->version) { bk_set_err(err, "out of memory"); bk_archive_free(a); return NULL; }
        a->package_count++;
    }

    for (size_t i = 0; i < bk_json_array_len(srcs); i++) {
        bk_json *s = bk_json_array_get(srcs, i);
        bk_source src;
        memset(&src, 0, sizeof(src));
        const char *type = bk_json_get_string(s, "type");
        const char *uri = bk_json_get_string(s, "uri");
        const char *suite = bk_json_get_string(s, "suite");
        src.type = (char *)(type ? type : "deb");
        src.uri = (char *)uri;
        src.suite = (char *)suite;
        src.options = (char *)bk_json_get_string(s, "options");
        bk_json *comps = bk_json_object_get(s, "components");
        if (!type || !uri || !suite || bk_json_typeof(s) != BK_JSON_OBJECT ||
            (comps && bk_json_typeof(comps) != BK_JSON_ARRAY)) {
            bk_set_err(err, "invalid source entry at index %zu", i);
            bk_archive_free(a);
            return NULL;
        }
        bool safe = bk_source_is_safe(&src);
        if (safe) {
            for (size_t c = 0; c < bk_json_array_len(comps); c++) {
                const char *cv = bk_json_string(bk_json_array_get(comps, c));
                if (!cv || !*cv) { safe = false; break; }
                for (const char *p = cv; *p; p++) if (!(isalnum((unsigned char)*p) || strchr("-._+", *p))) { safe = false; break; }
                if (!safe) break;
            }
        }
        if (!safe) {
            bk_set_err(err, "unsafe source entry at index %zu", i);
            bk_archive_free(a);
            return NULL;
        }
    }

    size_t scount = bk_json_array_len(sets);
    if (scount > BK_ZIP_MAX_ENTRIES) { bk_set_err(err, "too many settings"); bk_archive_free(a); return NULL; }
    a->settings = calloc(scount ? scount : 1, sizeof(*a->settings));
    bool *referenced = calloc(bk_zip_count(a->zip), sizeof(bool));
    if (!a->settings || !referenced) { free(referenced); bk_set_err(err, "out of memory"); bk_archive_free(a); return NULL; }
    int rc = 0;
    for (size_t i = 0; i < scount && rc == 0; i++) {
        bk_json *s = bk_json_array_get(sets, i);
        const char *kind = bk_json_get_string(s, "kind");
        const char *domain = bk_json_get_string(s, "domain");
        const char *group = bk_json_get_string(s, "groupId");
        const char *apath = bk_json_get_string(s, "archivePath");
        const char *sha = bk_json_get_string(s, "sha256");
        bk_json *sizev = bk_json_object_get(s, "size");
        bool is_tweak = kind && strcmp(kind, "tweak-prefs") == 0;
        bool is_group = kind && strcmp(kind, "app-group") == 0;
        if (bk_json_typeof(s) != BK_JSON_OBJECT || (!is_tweak && !is_group) || !bk_valid_domain(domain) ||
            (is_group && (!group || !bk_valid_domain(group) || bk_has_prefix(group, "com.apple."))) ||
            !hex64(sha) || !sizev || bk_json_typeof(sizev) != BK_JSON_NUMBER) {
            bk_set_err(err, "invalid setting entry at index %zu", i); rc = -1; break;
        }
        if (is_tweak) group = NULL;
        if (bk_has_prefix(domain, "com.apple.") || strcmp(domain, ".GlobalPreferences") == 0 || strcmp(domain, "NSGlobalDomain") == 0) {
            bk_set_err(err, "setting domain %s is not allowed in a backup", domain); rc = -1; break;
        }
        if (!validate_setting_path(kind, group, domain, apath)) {
            bk_set_err(err, "invalid setting archive path at index %zu", i); rc = -1; break;
        }
        long long sz = bk_json_get_int(s, "size", -1);
        if (sz < 0 || (uint64_t)sz > BK_ZIP_MAX_ENTRY_SIZE) { bk_set_err(err, "invalid setting size at index %zu", i); rc = -1; break; }
        int zi = bk_zip_find(a->zip, apath);
        if (zi < 0 || referenced[zi]) {
            bk_set_err(err, "%s setting blob is missing or duplicated", apath); rc = -1; break;
        }
        referenced[zi] = true;
        const bk_zip_entry *ze = bk_zip_entry_at(a->zip, (size_t)zi);
        if (ze->size != (uint64_t)sz) {
            bk_set_err(err, "size mismatch for %s", apath); rc = -1; break;
        }
        void *data = NULL; size_t dlen = 0; char *e = NULL;
        if (bk_zip_read_entry(a->zip, (size_t)zi, BK_ZIP_MAX_ENTRY_SIZE, &data, &dlen, &e) != 0) {
            bk_set_err(err, "cannot verify %s: %s", apath, e ? e : "error"); free(e); rc = -1; break;
        }
        char got[65];
        bk_sha256_hex(data, dlen, got);
        free(data);
        if (strcasecmp(got, sha) != 0) { bk_set_err(err, "checksum mismatch for %s", apath); rc = -1; break; }
        bk_archive_setting *as = &a->settings[i];
        as->domain = bk_strdup(domain);
        as->kind = bk_strdup(kind);
        as->group_id = group ? bk_strdup(group) : NULL;
        as->archive_path = bk_strdup(apath);
        as->sha256 = bk_strdup(sha);
        as->size = (size_t)sz;
        as->matched_package = dup_optional_string(s, "matchedPackage");
        as->sensitive = bk_json_get_bool(s, "sensitive", false);
        as->selected = bk_json_get_bool(s, "selected", true);
        if (!as->domain || !as->kind || !as->archive_path || !as->sha256) { bk_set_err(err, "out of memory"); rc = -1; break; }
        if (group && !as->group_id) { bk_set_err(err, "out of memory"); rc = -1; break; }
        a->setting_count++;
    }
    if (rc == 0) {
        for (size_t i = 0; i < bk_zip_count(a->zip); i++) {
            const bk_zip_entry *e = bk_zip_entry_at(a->zip, i);
            bool allowed = strcmp(e->name, "manifest.json") == 0 || strcmp(e->name, "packages.txt") == 0 ||
                           strcmp(e->name, "sources.txt") == 0 || strcmp(e->name, "checksums.json") == 0 ||
                           (bk_has_prefix(e->name, "settings/") && referenced[i]);
            if (!allowed) {
                bk_set_err(err, "unexpected archive entry %s", e->name); rc = -1; break;
            }
        }
    }
    free(referenced);
    if (rc != 0) { bk_archive_free(a); return NULL; }
    if (validate_text_hashes(a, a->zip, err) != 0) { bk_archive_free(a); return NULL; }
    return a;
}

const char *bk_archive_manifest_json(const bk_archive *a) { return a ? a->manifest_json : NULL; }
bk_json *bk_archive_manifest(const bk_archive *a) { return a ? a->manifest : NULL; }
const char *bk_archive_string(const bk_archive *a, const char *key) {
    return a && a->manifest ? bk_json_get_string(a->manifest, key) : NULL;
}
size_t bk_archive_package_count(const bk_archive *a) { return a ? a->package_count : 0; }
const bk_archive_package *bk_archive_package_at(const bk_archive *a, size_t i) {
    return (a && i < a->package_count) ? &a->packages[i] : NULL;
}
size_t bk_archive_setting_count(const bk_archive *a) { return a ? a->setting_count : 0; }
const bk_archive_setting *bk_archive_setting_at(const bk_archive *a, size_t i) {
    return (a && i < a->setting_count) ? &a->settings[i] : NULL;
}
int bk_archive_read_entry(const bk_archive *a, const char *name, size_t max_len,
                          void **out, size_t *out_len, char **err) {
    if (!a || !a->zip) { bk_set_err(err, "no archive"); return -1; }
    return bk_zip_read(a->zip, name, max_len, out, out_len, err);
}
char *bk_archive_packages_text(const bk_archive *a, char **err) {
    void *data = NULL; size_t len = 0;
    if (bk_zip_read(a->zip, "packages.txt", 4 * 1024 * 1024, &data, &len, err) != 0) return NULL;
    return data;
}
char *bk_archive_sources_text(const bk_archive *a, char **err) {
    void *data = NULL; size_t len = 0;
    if (bk_zip_read(a->zip, "sources.txt", 4 * 1024 * 1024, &data, &len, err) != 0) return NULL;
    return data;
}
