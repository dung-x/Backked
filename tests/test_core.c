#include "bk_archive.h"
#include "bk_dpkg.h"
#include "bk_json.h"
#include "bk_sources.h"
#include "bk_util.h"
#include "bk_zip.h"

#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static int failures = 0;
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #x); failures++; } } while (0)

typedef struct { bk_pkg *items; size_t len; } pkg_vec;

static int collect_pkg(const bk_pkg *p, void *ctx) {
    pkg_vec *v = ctx;
    v->items = realloc(v->items, (v->len + 1) * sizeof(*v->items));
    bk_pkg *d = &v->items[v->len++];
    memset(d, 0, sizeof(*d));
    d->package = bk_strdup(p->package);
    d->version = bk_strdup(p->version);
    d->architecture = bk_strdup(p->architecture);
    d->section = bk_strdup(p->section);
    d->priority = bk_strdup(p->priority);
    d->source = bk_strdup(p->source);
    d->tag = bk_strdup(p->tag);
    d->description = bk_strdup(p->description);
    d->status = bk_strdup(p->status);
    d->essential = p->essential; d->protected_pkg = p->protected_pkg; d->installed = p->installed;
    return 0;
}

static void test_sha_and_util(void) {
    char hex[65];
    bk_sha256_hex("abc", 3, hex);
    CHECK(strcmp(hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad") == 0);
    bk_sha256_hex("", 0, hex);
    CHECK(strcmp(hex, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855") == 0);
    const char *longmsg = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq";
    bk_sha256_hex(longmsg, strlen(longmsg), hex);
    CHECK(strcmp(hex, "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1") == 0);

    bk_buf b; bk_buf_init(&b);
    bk_buf_printf(&b, "%s=%d", "x", 42);
    CHECK(strcmp(b.data, "x=42") == 0);
    char *det = bk_buf_detach(&b);
    CHECK(strcmp(det, "x=42") == 0);
    free(det);

    CHECK(bk_path_is_safe_relative("settings/tweak-prefs/a.plist"));
    CHECK(!bk_path_is_safe_relative("../evil"));
    CHECK(!bk_path_is_safe_relative("/etc/passwd"));
    CHECK(!bk_path_is_safe_relative("a/../../b"));
    CHECK(!bk_path_is_safe_relative("a//b"));
    CHECK(!bk_path_is_safe_relative("a\\b"));
    CHECK(!bk_path_is_safe_relative("settings/./a"));
    CHECK(bk_valid_package_id("com.example.tweak"));
    CHECK(!bk_valid_package_id("bad id"));
    CHECK(bk_valid_package_id("gsc.iphoneos-arm64e"));
    CHECK(bk_valid_domain("com.example.tweak"));
    CHECK(!bk_valid_domain("com..bad"));
}

static void test_json(void) {
    char *err = NULL;
    const char *src = "{\"a\":1,\"b\":\"x\\n\\u00e9\\ud83d\\ude00\",\"c\":[true,false,null,-1.5e2],\"d\":{\"k\":\"v\"}}";
    bk_json *j = bk_json_parse(src, strlen(src), &err);
    CHECK(j != NULL);
    if (j) {
        CHECK(bk_json_get_int(j, "a", 0) == 1);
        CHECK(strcmp(bk_json_get_string(j, "b"), "x\né😀") == 0);
        bk_json *c = bk_json_object_get(j, "c");
        CHECK(bk_json_array_len(c) == 4);
        CHECK(bk_json_bool(bk_json_array_get(c, 0), false) == true);
        CHECK(bk_json_is_null(bk_json_array_get(c, 2)));
        CHECK(bk_json_number(bk_json_array_get(c, 3), 0) == -150.0);
        CHECK(strcmp(bk_json_get_string(bk_json_object_get(j, "d"), "k"), "v") == 0);
        bk_json_free(j);
    }
    free(err); err = NULL;
    CHECK(bk_json_parse("{\"a\":1,\"a\":2}", 13, &err) == NULL);
    CHECK(err != NULL);
    free(err); err = NULL;
    CHECK(bk_json_parse("[1,]", 4, &err) == NULL);
    free(err); err = NULL;
    CHECK(bk_json_parse("01", 2, &err) == NULL);
    free(err); err = NULL;
    CHECK(bk_json_parse("\"\\ud800\"", 8, &err) == NULL);
    free(err); err = NULL;

    bk_buf b; bk_buf_init(&b);
    bk_buf_putc(&b, '"');
    bk_json_escape(&b, "a\"b\\c\n\x01");
    bk_buf_putc(&b, '"');
    char *out = bk_buf_detach(&b);
    CHECK(strcmp(out, "\"a\\\"b\\\\c\\n\\u0001\"") == 0);
    bk_json *re = bk_json_parse(out, strlen(out), &err);
    CHECK(re && strcmp(bk_json_string(re), "a\"b\\c\n\x01") == 0);
    bk_json_free(re);
    free(out);
    free(err); err = NULL;
}

static void test_dpkg(void) {
    const char *status =
        "Package: firmware\n"
        "Status: install ok installed\n"
        "Priority: required\n"
        "Section: system\n"
        "Architecture: iphoneos-arm64\n"
        "Version: 1:15.0\n"
        "Essential: yes\n"
        "Description: virtual package\n"
        " More text.\n"
        "\n"
        "Package: com.example.tweak\n"
        "Status: install ok installed\n"
        "Priority: optional\n"
        "Section: Tweaks\n"
        "Architecture: iphoneos-arm64\n"
        "Version: 1.2.3\n"
        "Tag: role::tweak\n"
        "Description: Example\n"
        "\n"
        "Package: com.example.old\n"
        "Status: deinstall ok config-files\n"
        "Priority: optional\n"
        "Section: Tweaks\n"
        "Architecture: all\n"
        "Version: 1.0\n"
        "\n"
        "Package: com.example.helper\n"
        "Status: install ok installed\n"
        "Priority: optional\n"
        "Section: Utilities\n"
        "Architecture: iphoneos-arm64\n"
        "Version: 0.1\n";
    pkg_vec v = {0};
    char *err = NULL;
    CHECK(bk_dpkg_parse(status, strlen(status), collect_pkg, &v, &err) == 0);
    CHECK(v.len == 3);
    CHECK(v.len == 3 && strcmp(v.items[0].package, "firmware") == 0);
    CHECK(v.len == 3 && v.items[0].essential && bk_pkg_is_bootstrap(&v.items[0]));
    CHECK(v.len == 3 && !bk_pkg_is_tweak_candidate(&v.items[0], true));
    CHECK(v.len == 3 && bk_pkg_is_tweak_candidate(&v.items[1], false));
    CHECK(v.len == 3 && strcmp(bk_pkg_role(&v.items[1], false), "tweak") == 0);
    CHECK(v.len == 3 && strcmp(v.items[1].description, "Example") == 0);
    CHECK(v.len == 3 && bk_pkg_is_tweak_candidate(&v.items[2], true));
    CHECK(v.len == 3 && strcmp(bk_pkg_role(&v.items[2], true), "tweak") == 0);
    for (size_t i = 0; i < v.len; i++) bk_pkg_free(&v.items[i]);
    free(v.items);
    free(err); err = NULL;

    /* old package record was skipped by callback */
    const char *only_old = "Package: com.example.old\nStatus: deinstall ok config-files\nVersion: 1\n\n";
    v.items = NULL; v.len = 0; err = NULL;
    CHECK(bk_dpkg_parse(only_old, strlen(only_old), collect_pkg, &v, &err) == 0);
    CHECK(v.len == 0);
    free(err); err = NULL;
}

static void test_sources(void) {
    const char *one =
        "# comment\n"
        "deb https://repo.example.com/ ./ \n"
        "deb [arch=iphoneos-arm64 trusted=yes] https://repo.example.com/iphoneos ./ Packages\n"
        "deb-src https://repo.example.com/src ./ Sources\n"
        "deb https://repo.example.com/ ./ \n"
        "deb [arch=iphoneos-arm64 trusted=yes] https://SECOND.example/ ./ \n";
    bk_source_list l = {0};
    char *err = NULL;
    CHECK(bk_sources_parse(one, strlen(one), &l, &err) == 0);
    CHECK(l.len == 3);
    if (l.len == 3) {
        CHECK(strcmp(l.items[0].uri, "https://repo.example.com/") == 0);
        CHECK(strcmp(l.items[0].suite, "./") == 0);
        CHECK(l.items[0].component_count == 0);
        CHECK(strcmp(l.items[1].options, "arch=iphoneos-arm64 trusted=yes") == 0);
        CHECK(l.items[1].component_count == 1 && strcmp(l.items[1].components[0], "Packages") == 0);
        bk_buf out; bk_buf_init(&out);
        CHECK(bk_sources_serialize(&l, &out) == 0);
        CHECK(strstr(out.data, "deb [arch=iphoneos-arm64 trusted=yes] https://repo.example.com/iphoneos ./ Packages\n") != NULL);
        bk_source_list again = {0};
        CHECK(bk_sources_parse(out.data, out.len, &again, &err) == 0);
        CHECK(again.len == 3 && bk_source_equal(&again.items[2], &l.items[2]));
        bk_source_list_free(&again);
        bk_buf_free(&out);
    }
    bk_source_list_free(&l);

    const char *deb822 =
        "Types: deb\n"
        "URIs: https://repo.example.com/iphoneos\n"
        "Suites: ./\n"
        "Components:\n"
        "# a comment\n"
        "Architectures: iphoneos-arm64\n"
        "Enabled: yes\n"
        "X-Repolib-Name: Example\n"
        "\n"
        "Types: deb\n"
        "URIs: https://disabled.example/\n"
        "Suites: stable\n"
        "Enabled: no\n"
        "\n"
        "Types: deb\n"
        "URIs: https://multi.example/a https://multi.example/b\n"
        "Suites: stable testing\n"
        "Components: main contrib\n";
    err = NULL;
    CHECK(bk_sources_parse(deb822, strlen(deb822), &l, &err) == 0);
    CHECK(l.len == 5);
    if (l.len == 5) {
        CHECK(strcmp(l.items[0].uri, "https://repo.example.com/iphoneos") == 0);
        CHECK(strcmp(l.items[0].options, "arch=iphoneos-arm64") == 0);
        CHECK(strcmp(l.items[4].suite, "testing") == 0);
        CHECK(l.items[4].component_count == 2);
    }
    bk_source_list_free(&l);

    const char *bad = "deb https://example.com/ ./ stable\n";
    const char *bad2 = "deb [arch=x]] https://example.com/ ./ stable\n";
    const char *bad3 = "deb ftp://example.com/ ./ stable\n";
    err = NULL; CHECK(bk_sources_parse(bad, strlen(bad), &l, &err) == 0); bk_source_list_free(&l); free(err); err = NULL;
    CHECK(bk_sources_parse(bad2, strlen(bad2), &l, &err) != 0); free(err); err = NULL;
    CHECK(bk_sources_parse(bad3, strlen(bad3), &l, &err) != 0); free(err); err = NULL;
}

static char *make_manifest(const char *sha, size_t size, bool wrong_hash, const char *extra_setting) {
    bk_buf b; bk_buf_init(&b);
    bk_buf_printf(&b,
        "{\"format\":1,\"id\":\"test-backup\",\"createdAt\":\"2026-12-23T00:00:00Z\","
        "\"ios\":\"15.0\",\"layout\":\"rootless\",\"arch\":\"iphoneos-arm64\","
        "\"packages\":[{\"id\":\"com.example.tweak\",\"version\":\"1.2.3\",\"architecture\":\"iphoneos-arm64\","
        "\"role\":\"tweak\",\"source\":\"repo.example\",\"manual\":true,\"selected\":true}],"
        "\"sources\":[{\"type\":\"deb\",\"uri\":\"https://repo.example.com/\",\"suite\":\"./\",\"components\":[]}],"
        "\"settings\":[{\"kind\":\"tweak-prefs\",\"domain\":\"com.example.tweak\","
        "\"archivePath\":\"settings/tweak-prefs/com.example.tweak.plist\","
        "\"sha256\":\"%s\",\"size\":%zu,\"matchedPackage\":\"com.example.tweak\",\"sensitive\":false,\"selected\":true}",
        wrong_hash ? "0000000000000000000000000000000000000000000000000000000000000000" : sha, size);
    if (extra_setting) bk_buf_printf(&b, ",%s", extra_setting);
    bk_buf_puts(&b, "]}");
    return bk_buf_detach(&b);
}

static void test_archive(void) {
    const char *setting = "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Enabled</key><true/></dict></plist>";
    size_t slen = strlen(setting);
    char sha[65];
    bk_sha256_hex(setting, slen, sha);
    char *manifest = make_manifest(sha, slen, false, NULL);
    bk_archive_blob blobs[] = {{"settings/tweak-prefs/com.example.tweak.plist", setting, slen}};
    const char *packages = "com.example.tweak=1.2.3\n";
    const char *sources = "deb https://repo.example.com/ ./\n";
    char path[512];
    snprintf(path, sizeof(path), "/tmp/backked-test-XXXXXX");
    int fd = mkstemp(path); if (fd >= 0) close(fd); unlink(path);
    char *err = NULL;
    CHECK(bk_archive_write(path, manifest, packages, sources, blobs, 1, &err) == 0);
    if (err) { fprintf(stderr, "archive write error: %s\n", err); free(err); err = NULL; }

    bk_archive *a = bk_archive_open(path, &err);
    CHECK(a != NULL);
    if (a) {
        CHECK(bk_archive_package_count(a) == 1);
        CHECK(strcmp(bk_archive_package_at(a, 0)->name, "com.example.tweak") == 0);
        CHECK(strcmp(bk_archive_package_at(a, 0)->version, "1.2.3") == 0);
        CHECK(bk_archive_package_at(a, 0)->manual);
        CHECK(bk_archive_setting_count(a) == 1);
        const bk_archive_setting *s = bk_archive_setting_at(a, 0);
        CHECK(strcmp(s->domain, "com.example.tweak") == 0);
        CHECK(strcmp(s->sha256, sha) == 0);
        CHECK(s->size == slen);
        CHECK(strcmp(bk_archive_string(a, "layout"), "rootless") == 0);
        void *data = NULL; size_t len = 0;
        CHECK(bk_archive_read_entry(a, "settings/tweak-prefs/com.example.tweak.plist", 4096, &data, &len, &err) == 0);
        CHECK(len == slen && memcmp(data, setting, slen) == 0);
        free(data);
        char *pt = bk_archive_packages_text(a, &err);
        CHECK(pt && strcmp(pt, packages) == 0);
        free(pt);
        bk_archive_free(a);
    }
    free(err); err = NULL;

    /* Tamper with stored payload, keeping sizes intact. */
    int tfd = open(path, O_RDWR);
    CHECK(tfd >= 0);
    if (tfd >= 0) {
        char buf[8192];
        ssize_t n = pread(tfd, buf, sizeof(buf), 0);
        for (ssize_t i = 0; i + 5 < n; i++) {
            if (memcmp(buf + i, "Enabled", 7) == 0) {
                buf[i] ^= 1;
                ssize_t written = pwrite(tfd, buf + i, 1, i);
                CHECK(written == 1);
                break;
            }
        }
        close(tfd);
    }
    CHECK(bk_archive_open(path, &err) == NULL);
    free(err); err = NULL;

    /* Wrong digest must be rejected. */
    unlink(path);
    free(manifest);
    manifest = make_manifest(sha, slen, true, NULL);
    CHECK(bk_archive_write(path, manifest, packages, sources, blobs, 1, &err) != 0);
    CHECK(err != NULL);
    CHECK(access(path, F_OK) != 0);
    free(err); err = NULL;

    /* Apple/system pref domains are rejected. */
    char bad_setting[1024];
    snprintf(bad_setting, sizeof(bad_setting),
        "{\"kind\":\"tweak-prefs\",\"domain\":\"com.apple.springboard\",\"archivePath\":\"settings/tweak-prefs/com.apple.springboard.plist\","
        "\"sha256\":\"%s\",\"size\":%zu}", sha, slen);
    free(manifest);
    manifest = make_manifest(sha, slen, false, bad_setting);
    bk_archive_blob bad_blobs[] = {
        {"settings/tweak-prefs/com.example.tweak.plist", setting, slen},
        {"settings/tweak-prefs/com.apple.springboard.plist", setting, slen}
    };
    CHECK(bk_archive_write(path, manifest, packages, sources, bad_blobs, 2, &err) != 0);
    free(err); err = NULL;
    free(manifest);
    unlink(path);

    /* ZIP writer rejects duplicate and unsafe names. */
    bk_zip_writer *w = bk_zip_writer_open(path, &err);
    CHECK(w != NULL);
    if (w) {
        CHECK(bk_zip_writer_add(w, "a.txt", "hello", 5, &err) == 0);
        CHECK(bk_zip_writer_add(w, "b.txt", "world", 5, &err) == 0);
        CHECK(bk_zip_writer_finish(w, &err) == 0);
        bk_zip_writer_free(w);
        int zfd = open(path, O_RDWR);
        if (zfd >= 0) {
            char buf[4096]; ssize_t n = pread(zfd, buf, sizeof(buf), 0);
            int patched = 0;
            for (ssize_t i = 0; i + 5 <= n; i++) if (memcmp(buf + i, "b.txt", 5) == 0) {
                memcpy(buf + i, "../x1", 5); patched = 1; break;
            }
            if (patched && n > 0) {
                ssize_t written = pwrite(zfd, buf, (size_t)n, 0);
                CHECK(written == n);
            }
            close(zfd);
        }
        CHECK(bk_zip_open(path, &err) == NULL);
        free(err); err = NULL;
        unlink(path);
        /* Unsafe names poison the writer so partially written archives cannot survive. */
        w = bk_zip_writer_open(path, &err);
        CHECK(w != NULL);
        CHECK(bk_zip_writer_add(w, "../evil", "x", 1, &err) != 0); free(err); err = NULL;
        CHECK(bk_zip_writer_finish(w, &err) != 0); free(err); err = NULL;
        bk_zip_writer_free(w);
        CHECK(access(path, F_OK) != 0);
        w = bk_zip_writer_open(path, &err);
        CHECK(w != NULL);
        CHECK(bk_zip_writer_add(w, "dup", "one", 3, &err) == 0);
        CHECK(bk_zip_writer_add(w, "dup", "two", 3, &err) != 0); free(err); err = NULL;
        CHECK(bk_zip_writer_finish(w, &err) != 0); free(err); err = NULL;
        bk_zip_writer_free(w);
        CHECK(access(path, F_OK) != 0);
    }
}

int main(void) {
    test_sha_and_util();
    test_json();
    test_dpkg();
    test_sources();
    test_archive();
    if (failures) { fprintf(stderr, "%d test(s) failed\n", failures); return 1; }
    printf("all core tests passed\n");
    return 0;
}
