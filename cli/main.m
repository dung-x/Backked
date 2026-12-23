#import <Foundation/Foundation.h>
#import "BKDaemonClient.h"

#import "bk_archive.h"
#import "bk_json.h"

#import <errno.h>
#import <string.h>
#import <sys/stat.h>
#import <unistd.h>

static void BKCLIUsage(FILE *out) {
    fprintf(out,
        "Backked CLI\n"
        "\n"
        "Usage:\n"
        "  backked-cli ping\n"
        "  backked-cli scan [--json]\n"
        "  backked-cli list [--json]\n"
        "  backked-cli export [--label NAME] [--packages id,id,...] [--settings path,path,...]\n"
        "                      [--no-settings] [--output FILE] [--json]\n"
        "  backked-cli inspect FILE.backked [--json]\n"
        "  backked-cli restore FILE.backked [--dry-run] [--no-packages] [--no-settings]\n"
        "                      [--no-sources] [--no-snapshot] [--setting PATH] [--json]\n"
        "  backked-cli delete FILE.backked\n"
        "  backked-cli respring\n"
        "\n"
        "Creating, restoring and saving backups is done by the Backked helper service (backkedd).\n"
        "Backups are unencrypted local files stored under /var/mobile/Library/Application Support/Backked.\n");
}

static BOOL BKCLIWait(dispatch_semaphore_t sem, NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    for (;;) {
        if (dispatch_semaphore_wait(sem, DISPATCH_TIME_NOW) == 0) return YES;
        if ([deadline timeIntervalSinceNow] <= 0) return NO;
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
}

static void BKCLIPrintJSON(id object) {
    if (!object || ![NSJSONSerialization isValidJSONObject:object]) {
        fprintf(stderr, "Could not encode JSON output.\n");
        return;
    }
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:NSJSONWritingPrettyPrinted error:&error];
    if (!data) {
        fprintf(stderr, "Could not encode JSON output: %s\n", error.localizedDescription.UTF8String ?: "unknown error");
        return;
    }
    fwrite(data.bytes, 1, data.length, stdout);
    fputc('\n', stdout);
}

static NSString *BKCLIString(id value, NSString *fallback) {
    return [value isKindOfClass:[NSString class]] ? (NSString *)value : fallback;
}

static NSString *BKCLIFormatBytes(unsigned long long bytes) {
    if (bytes < 1024) return [NSString stringWithFormat:@"%llu B", bytes];
    double value = (double)bytes;
    NSArray<NSString *> *units = @[@"KB", @"MB", @"GB"];
    NSUInteger index = 0;
    value /= 1024.0;
    while (value >= 1024.0 && index + 1 < units.count) { value /= 1024.0; index++; }
    return [NSString stringWithFormat:@"%.1f %@", value, units[index]];
}

static NSString *BKCLIDaemonError(NSString *message) {
    if (message.length) return message;
    return @"The Backked helper service (backkedd) is unavailable. Reinstall Backked or userspace-reboot / restart the helper.";
}

static NSArray<NSString *> *BKCLISplitList(NSString *value) {
    NSMutableArray<NSString *> *items = [NSMutableArray array];
    for (NSString *part in [value componentsSeparatedByString:@","]) {
        NSString *trimmed = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length) [items addObject:trimmed];
    }
    return items;
}

static NSData *BKCLIReadFile(NSString *path, NSError **error) {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Cannot open %@: %s", path, strerror(errno)] }];
        return nil;
    }
    if (!S_ISREG(st.st_mode) || S_ISLNK(st.st_mode)) {
        if (error) *error = [NSError errorWithDomain:@"com.backked.cli" code:2 userInfo:@{ NSLocalizedDescriptionKey: @"The selected path is not a regular file." }];
        return nil;
    }
    if (st.st_size <= 0 || st.st_size > 160LL * 1024 * 1024) {
        if (error) *error = [NSError errorWithDomain:@"com.backked.cli" code:3 userInfo:@{ NSLocalizedDescriptionKey: @"The archive is empty or exceeds the supported size." }];
        return nil;
    }
    return [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:error];
}

static int BKCLIPing(BOOL jsonOutput) {
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block NSDictionary *info = nil;
    __block NSString *failure = nil;
    [[BKDaemonClient sharedClient] pingWithReply:^(NSDictionary<NSString *, id> *reply, NSString *errorMessage) {
        info = reply; failure = errorMessage;
        dispatch_semaphore_signal(sem);
    }];
    if (!BKCLIWait(sem, 8.0)) failure = @"Timed out waiting for the Backked helper service.";
    if (!info) {
        fprintf(stderr, "%s\n", BKCLIDaemonError(failure).UTF8String);
        return 1;
    }
    if (jsonOutput) {
        BKCLIPrintJSON(info);
        return 0;
    }
    printf("service: %s\nversion: %s\nlayout: %s\npid: %s\nuid: %s\n",
           BKCLIString(info[@"service"], @"?").UTF8String,
           BKCLIString(info[@"version"], @"?").UTF8String,
           BKCLIString(info[@"layout"], @"?").UTF8String,
           [info[@"pid"] description].UTF8String ?: "?",
           [info[@"uid"] description].UTF8String ?: "?");
    return 0;
}

static int BKCLIScan(BOOL jsonOutput) {
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block NSDictionary *scan = nil;
    __block NSString *failure = nil;
    [[BKDaemonClient sharedClient] scanBackupWithReply:^(NSDictionary<NSString *, id> *reply, NSString *errorMessage) {
        scan = reply; failure = errorMessage;
        dispatch_semaphore_signal(sem);
    }];
    if (!BKCLIWait(sem, 40.0)) failure = @"Timed out while scanning.";
    if (!scan) {
        fprintf(stderr, "%s\n", BKCLIDaemonError(failure).UTF8String);
        return 1;
    }
    if (jsonOutput) {
        BKCLIPrintJSON(scan);
        return 0;
    }
    NSArray *packages = [scan[@"packages"] isKindOfClass:[NSArray class]] ? scan[@"packages"] : @[];
    NSArray *settings = [scan[@"settings"] isKindOfClass:[NSArray class]] ? scan[@"settings"] : @[];
    NSArray *sources = [scan[@"sources"] isKindOfClass:[NSArray class]] ? scan[@"sources"] : @[];
    NSArray *warnings = [scan[@"warnings"] isKindOfClass:[NSArray class]] ? scan[@"warnings"] : @[];
    printf("Packages (%lu):\n", (unsigned long)packages.count);
    for (NSDictionary *pkg in packages) {
        if (![pkg isKindOfClass:[NSDictionary class]]) continue;
        BOOL selected = ![pkg[@"selected"] isKindOfClass:[NSNumber class]] || [pkg[@"selected"] boolValue];
        printf("  %s %s %s%s\n", [pkg[@"id"] description].UTF8String ?: "?",
               BKCLIString(pkg[@"version"], @"?").UTF8String,
               BKCLIString(pkg[@"role"], @"tweak").UTF8String,
               selected ? "" : " (deselected)");
    }
    printf("\nPreferences (%lu):\n", (unsigned long)settings.count);
    for (NSDictionary *setting in settings) {
        if (![setting isKindOfClass:[NSDictionary class]]) continue;
        BOOL selected = [setting[@"selected"] isKindOfClass:[NSNumber class]] && [setting[@"selected"] boolValue];
        BOOL sensitive = [setting[@"sensitive"] isKindOfClass:[NSNumber class]] && [setting[@"sensitive"] boolValue];
        printf("  %s%s%s%s\n", BKCLIString(setting[@"archivePath"], @"?").UTF8String,
               selected ? " [selected]" : " [deselected]",
               sensitive ? " [sensitive]" : "",
               [setting[@"matchedPackage"] isKindOfClass:[NSString class]] ? [[@" matched=" stringByAppendingString:setting[@"matchedPackage"]] UTF8String] : "");
    }
    printf("\nAPT sources (%lu):\n", (unsigned long)sources.count);
    for (NSDictionary *source in sources) {
        if (![source isKindOfClass:[NSDictionary class]]) continue;
        NSString *type = BKCLIString(source[@"type"], @"deb");
        NSString *uri = BKCLIString(source[@"uri"], @"");
        NSString *suite = BKCLIString(source[@"suite"], @"");
        printf("  %s %s %s\n", type.UTF8String, uri.UTF8String, suite.UTF8String);
    }
    if (warnings.count) {
        printf("\nWarnings (%lu):\n", (unsigned long)warnings.count);
        for (id warning in warnings) {
            if ([warning isKindOfClass:[NSString class]]) printf("  - %s\n", [(NSString *)warning UTF8String]);
        }
    }
    return 0;
}

static int BKCLIList(BOOL jsonOutput) {
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block NSArray<NSDictionary *> *items = nil;
    __block NSString *failure = nil;
    [[BKDaemonClient sharedClient] listArchivesWithReply:^(NSArray<NSDictionary<NSString *, id> *> *reply, NSString *errorMessage) {
        items = reply; failure = errorMessage;
        dispatch_semaphore_signal(sem);
    }];
    if (!BKCLIWait(sem, 30.0)) failure = @"Timed out listing backups.";
    if (!items) {
        fprintf(stderr, "%s\n", BKCLIDaemonError(failure).UTF8String);
        return 1;
    }
    if (jsonOutput) {
        BKCLIPrintJSON(items);
        return 0;
    }
    if (items.count == 0) {
        printf("No saved backups.\n");
        return 0;
    }
    for (NSDictionary *item in items) {
        BOOL valid = [item[@"valid"] isKindOfClass:[NSNumber class]] && [item[@"valid"] boolValue];
        if (!valid) {
            printf("%s  INVALID: %s\n", BKCLIString(item[@"fileName"], @"?").UTF8String,
                   BKCLIString(item[@"error"], @"unknown error").UTF8String);
            continue;
        }
        unsigned long long size = [item[@"size"] isKindOfClass:[NSNumber class]] ? [item[@"size"] unsignedLongLongValue] : 0;
        printf("%s  %s  %s  pkgs=%s  prefs=%s  layout=%s  %s\n",
               BKCLIString(item[@"fileName"], @"?").UTF8String,
               BKCLIString(item[@"createdAt"], @"?").UTF8String,
               BKCLIString(item[@"label"], @"").UTF8String,
               [item[@"packageCount"] description].UTF8String ?: "?",
               [item[@"settingCount"] description].UTF8String ?: "?",
               BKCLIString(item[@"layout"], @"?").UTF8String,
               BKCLIFormatBytes(size).UTF8String);
    }
    return 0;
}

static int BKCLIExport(NSArray<NSString *> *args) {
    NSString *label = nil;
    NSString *outputPath = nil;
    NSArray<NSString *> *packageIds = nil;
    NSArray<NSString *> *settingPaths = nil;
    BOOL noSettings = NO;
    BOOL jsonOutput = NO;
    for (NSUInteger i = 0; i < args.count; i++) {
        NSString *arg = args[i];
        if ([arg isEqualToString:@"--json"]) jsonOutput = YES;
        else if ([arg isEqualToString:@"--no-settings"]) noSettings = YES;
        else if ([arg isEqualToString:@"--label"] && i + 1 < args.count) label = args[++i];
        else if ([arg isEqualToString:@"--output"] && i + 1 < args.count) outputPath = args[++i];
        else if ([arg isEqualToString:@"--packages"] && i + 1 < args.count) packageIds = BKCLISplitList(args[++i]);
        else if ([arg isEqualToString:@"--settings"] && i + 1 < args.count) settingPaths = BKCLISplitList(args[++i]);
        else {
            fprintf(stderr, "Unknown or incomplete export option: %s\n", arg.UTF8String);
            return 2;
        }
    }
    NSMutableDictionary *selection = [NSMutableDictionary dictionary];
    if (label) selection[@"label"] = label;
    if (packageIds) selection[@"packageIds"] = packageIds;
    if (settingPaths) selection[@"settingPaths"] = settingPaths;
    else if (noSettings) selection[@"settingPaths"] = @[];

    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block NSDictionary *item = nil;
    __block NSString *failure = nil;
    [[BKDaemonClient sharedClient] createBackupWithSelection:selection reply:^(NSDictionary<NSString *, id> *reply, NSString *errorMessage) {
        item = reply; failure = errorMessage;
        dispatch_semaphore_signal(sem);
    }];
    if (!BKCLIWait(sem, 90.0)) failure = @"Timed out while creating the backup.";
    if (!item) {
        fprintf(stderr, "%s\n", BKCLIDaemonError(failure).UTF8String);
        return 1;
    }

    if (outputPath.length) {
        NSString *fileName = BKCLIString(item[@"fileName"], @"");
        dispatch_semaphore_t loadSem = dispatch_semaphore_create(0);
        __block NSData *archiveData = nil;
        __block NSString *loadFailure = nil;
        [[BKDaemonClient sharedClient] loadArchiveNamed:fileName reply:^(NSData *reply, NSString *errorMessage) {
            archiveData = reply; loadFailure = errorMessage;
            dispatch_semaphore_signal(loadSem);
        }];
        if (!BKCLIWait(loadSem, 60.0)) loadFailure = @"Timed out loading the saved backup.";
        if (!archiveData) {
            fprintf(stderr, "Saved as %s, but could not copy to %s: %s\n", fileName.UTF8String, outputPath.UTF8String, BKCLIDaemonError(loadFailure).UTF8String);
            return 1;
        }
        NSString *standard = [outputPath stringByStandardizingPath];
        NSString *dir = [standard stringByDeletingLastPathComponent];
        NSError *writeError = nil;
        if (![[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&writeError] ||
            ![archiveData writeToFile:standard options:NSDataWritingAtomic error:&writeError]) {
            fprintf(stderr, "Could not write %s: %s\n", outputPath.UTF8String, writeError.localizedDescription.UTF8String ?: "unknown error");
            return 1;
        }
        chmod(standard.fileSystemRepresentation, 0600);
        item = [item mutableCopy];
        ((NSMutableDictionary *)item)[@"outputPath"] = standard;
    }

    if (jsonOutput) {
        BKCLIPrintJSON(item);
        return 0;
    }
    printf("Saved %s\n", BKCLIString(item[@"fileName"], @"?").UTF8String);
    printf("  label: %s\n", BKCLIString(item[@"label"], @"").UTF8String);
    printf("  packages: %s\n", [item[@"packageCount"] description].UTF8String ?: "?");
    printf("  preferences: %s\n", [item[@"settingCount"] description].UTF8String ?: "?");
    printf("  warnings: %s\n", [item[@"warningsCount"] description].UTF8String ?: "?");
    if (outputPath.length) printf("  copied to: %s\n", BKCLIString(item[@"outputPath"], outputPath).UTF8String);
    printf("This backup is an unencrypted local file. Keep it private.\n");
    return 0;
}

static NSDictionary *BKCLIInspectArchiveAtPath(NSString *path, NSString **errorMessage) {
    char *cError = NULL;
    bk_archive *archive = bk_archive_open(path.fileSystemRepresentation, &cError);
    if (!archive) {
        if (errorMessage) *errorMessage = cError ? [NSString stringWithUTF8String:cError] : @"Invalid Backked archive.";
        free(cError);
        return nil;
    }
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    const char *keys[] = { "format", "id", "createdAt", "label", "ios", "layout", "arch", "packageManager", "privacy" };
    for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); i++) {
        const char *value = bk_archive_string(archive, keys[i]);
        if (value) out[[NSString stringWithUTF8String:keys[i]]] = [NSString stringWithUTF8String:value];
    }
    NSMutableArray *packages = [NSMutableArray array];
    for (size_t i = 0; i < bk_archive_package_count(archive); i++) {
        const bk_archive_package *p = bk_archive_package_at(archive, i);
        if (!p || !p->name) continue;
        NSMutableDictionary *entry = [@{
            @"id": [NSString stringWithUTF8String:p->name] ?: @"",
            @"version": p->version ? [NSString stringWithUTF8String:p->version] : @"",
            @"selected": @(p->selected),
            @"manual": @(p->manual),
        } mutableCopy];
        if (p->role) entry[@"role"] = [NSString stringWithUTF8String:p->role];
        if (p->architecture) entry[@"architecture"] = [NSString stringWithUTF8String:p->architecture];
        [packages addObject:entry];
    }
    out[@"packages"] = packages;
    NSMutableArray *settings = [NSMutableArray array];
    for (size_t i = 0; i < bk_archive_setting_count(archive); i++) {
        const bk_archive_setting *s = bk_archive_setting_at(archive, i);
        if (!s || !s->archive_path) continue;
        NSMutableDictionary *entry = [@{
            @"kind": s->kind ? [NSString stringWithUTF8String:s->kind] : @"",
            @"domain": s->domain ? [NSString stringWithUTF8String:s->domain] : @"",
            @"archivePath": [NSString stringWithUTF8String:s->archive_path] ?: @"",
            @"size": @(s->size),
            @"sensitive": @(s->sensitive),
            @"selected": @(s->selected),
        } mutableCopy];
        if (s->group_id) entry[@"groupId"] = [NSString stringWithUTF8String:s->group_id];
        if (s->matched_package) entry[@"matchedPackage"] = [NSString stringWithUTF8String:s->matched_package];
        [settings addObject:entry];
    }
    out[@"settings"] = settings;
    NSArray *sources = @[];
    const char *manifestJSON = bk_archive_manifest_json(archive);
    if (manifestJSON) {
        NSData *data = [NSData dataWithBytes:manifestJSON length:strlen(manifestJSON)];
        id manifest = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([manifest isKindOfClass:[NSDictionary class]]) {
            id srcs = ((NSDictionary *)manifest)[@"sources"];
            if ([srcs isKindOfClass:[NSArray class]]) sources = srcs;
            id warnings = ((NSDictionary *)manifest)[@"warnings"];
            if ([warnings isKindOfClass:[NSArray class]]) out[@"warnings"] = warnings;
        }
    }
    out[@"sources"] = sources;
    out[@"packageCount"] = @(bk_archive_package_count(archive));
    out[@"settingCount"] = @(bk_archive_setting_count(archive));
    bk_archive_free(archive);
    return out;
}

static int BKCLIInspect(NSArray<NSString *> *args) {
    NSString *path = nil;
    BOOL jsonOutput = NO;
    for (NSString *arg in args) {
        if ([arg isEqualToString:@"--json"]) jsonOutput = YES;
        else if (!path) path = arg;
        else {
            fprintf(stderr, "Unknown inspect option: %s\n", arg.UTF8String);
            return 2;
        }
    }
    if (!path.length) {
        fprintf(stderr, "inspect requires a .backked file path.\n");
        return 2;
    }
    NSError *readError = nil;
    NSData *data = BKCLIReadFile(path, &readError);
    if (!data) {
        fprintf(stderr, "%s\n", readError.localizedDescription.UTF8String ?: "Could not read archive.");
        return 1;
    }
    NSString *tempDir = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"BackkedInspect-" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
    NSError *error = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:tempDir withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @(0700) } error:&error]) {
        fprintf(stderr, "%s\n", error.localizedDescription.UTF8String ?: "Could not create temporary directory.");
        return 1;
    }
    NSString *tempPath = [tempDir stringByAppendingPathComponent:@"archive.backked"];
    if (![data writeToFile:tempPath options:NSDataWritingAtomic error:&error]) {
        fprintf(stderr, "%s\n", error.localizedDescription.UTF8String ?: "Could not stage archive.");
        [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
        return 1;
    }
    NSString *inspectError = nil;
    NSDictionary *summary = BKCLIInspectArchiveAtPath(tempPath, &inspectError);
    [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
    if (!summary) {
        fprintf(stderr, "Invalid Backked archive: %s\n", inspectError.UTF8String ?: "unknown error");
        return 1;
    }
    if (jsonOutput) {
        BKCLIPrintJSON(summary);
        return 0;
    }
    printf("Archive: %s\n", path.UTF8String);
    printf("  id: %s\n  label: %s\n  created: %s\n  layout: %s\n  iOS: %s\n  arch: %s\n  packages: %s\n  settings: %s\n",
           BKCLIString(summary[@"id"], @"").UTF8String,
           BKCLIString(summary[@"label"], @"").UTF8String,
           BKCLIString(summary[@"createdAt"], @"").UTF8String,
           BKCLIString(summary[@"layout"], @"").UTF8String,
           BKCLIString(summary[@"ios"], @"").UTF8String,
           BKCLIString(summary[@"arch"], @"").UTF8String,
           [summary[@"packageCount"] description].UTF8String ?: "0",
           [summary[@"settingCount"] description].UTF8String ?: "0");
    printf("Packages:\n");
    for (NSDictionary *pkg in summary[@"packages"]) {
        printf("  %s %s%s\n", BKCLIString(pkg[@"id"], @"?").UTF8String, BKCLIString(pkg[@"version"], @"?").UTF8String,
               [pkg[@"selected"] boolValue] ? "" : " (deselected)");
    }
    printf("Settings:\n");
    for (NSDictionary *setting in summary[@"settings"]) {
        printf("  %s%s%s\n", BKCLIString(setting[@"archivePath"], @"?").UTF8String,
               [setting[@"sensitive"] boolValue] ? " [sensitive]" : "",
               [setting[@"selected"] boolValue] ? "" : " (deselected)");
    }
    printf("Sources:\n");
    for (NSDictionary *source in summary[@"sources"]) {
        if (![source isKindOfClass:[NSDictionary class]]) continue;
        printf("  %s %s %s\n", BKCLIString(source[@"type"], @"deb").UTF8String,
               BKCLIString(source[@"uri"], @"").UTF8String, BKCLIString(source[@"suite"], @"").UTF8String);
    }
    if ([summary[@"warnings"] isKindOfClass:[NSArray class]] && [summary[@"warnings"] count]) {
        printf("Warnings:\n");
        for (id warning in summary[@"warnings"]) if ([warning isKindOfClass:[NSString class]]) printf("  - %s\n", [(NSString *)warning UTF8String]);
    }
    printf("This archive is unencrypted.\n");
    return 0;
}

static int BKCLIRestore(NSArray<NSString *> *args) {
    NSString *path = nil;
    BOOL dryRun = NO, restorePackages = YES, restoreSettings = YES, installSources = YES, snapshot = YES;
    BOOL jsonOutput = NO;
    NSMutableArray<NSString *> *settingPaths = [NSMutableArray array];
    for (NSUInteger i = 0; i < args.count; i++) {
        NSString *arg = args[i];
        if ([arg isEqualToString:@"--json"]) jsonOutput = YES;
        else if ([arg isEqualToString:@"--dry-run"]) dryRun = YES;
        else if ([arg isEqualToString:@"--no-packages"]) restorePackages = NO;
        else if ([arg isEqualToString:@"--no-settings"]) restoreSettings = NO;
        else if ([arg isEqualToString:@"--no-sources"]) installSources = NO;
        else if ([arg isEqualToString:@"--no-snapshot"]) snapshot = NO;
        else if ([arg isEqualToString:@"--setting"] && i + 1 < args.count) [settingPaths addObject:args[++i]];
        else if (!path) path = arg;
        else {
            fprintf(stderr, "Unknown or incomplete restore option: %s\n", arg.UTF8String);
            return 2;
        }
    }
    if (!path.length) {
        fprintf(stderr, "restore requires a .backked file path.\n");
        return 2;
    }
    NSError *readError = nil;
    NSData *data = BKCLIReadFile(path, &readError);
    if (!data) {
        fprintf(stderr, "%s\n", readError.localizedDescription.UTF8String ?: "Could not read archive.");
        return 1;
    }
    NSMutableDictionary *options = [@{
        @"dryRun": @(dryRun),
        @"restorePackages": @(restorePackages),
        @"restoreSettings": @(restoreSettings),
        @"installMissingSources": @(installSources),
        @"snapshot": @(snapshot),
    } mutableCopy];
    if (settingPaths.count) options[@"settingPaths"] = settingPaths;

    if (!dryRun && geteuid() != 0) {
        /* The helper performs the privileged work; no local root required. */
    }
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block NSDictionary *report = nil;
    __block NSString *failure = nil;
    [[BKDaemonClient sharedClient] restoreArchiveData:data options:options reply:^(NSDictionary<NSString *, id> *reply, NSString *errorMessage) {
        report = reply; failure = errorMessage;
        dispatch_semaphore_signal(sem);
    }];
    if (!BKCLIWait(sem, 15.0 * 60.0)) failure = @"Timed out waiting for the restore.";
    if (!report) {
        fprintf(stderr, "%s\n", BKCLIDaemonError(failure).UTF8String);
        return 1;
    }
    if (jsonOutput) {
        BKCLIPrintJSON(report);
        return [report[@"ok"] boolValue] ? 0 : 1;
    }
    BOOL ok = [report[@"ok"] boolValue];
    NSDictionary *plan = [report[@"plan"] isKindOfClass:[NSDictionary class]] ? report[@"plan"] : @{};
    NSArray *toInstall = [plan[@"packagesToInstall"] isKindOfClass:[NSArray class]] ? plan[@"packagesToInstall"] : @[];
    NSArray *present = [plan[@"packagesPresent"] isKindOfClass:[NSArray class]] ? plan[@"packagesPresent"] : @[];
    NSArray *sourcesToAdd = [plan[@"sourcesToAdd"] isKindOfClass:[NSArray class]] ? plan[@"sourcesToAdd"] : @[];
    NSArray *settingsToRestore = [plan[@"settingsToRestore"] isKindOfClass:[NSArray class]] ? plan[@"settingsToRestore"] : @[];
    NSArray *skipped = [plan[@"settingsSkipped"] isKindOfClass:[NSArray class]] ? plan[@"settingsSkipped"] : @[];
    NSDictionary *archiveInfo = [report[@"archive"] isKindOfClass:[NSDictionary class]] ? report[@"archive"] : @{};
    printf("Archive: %s (%s)\n", BKCLIString(archiveInfo[@"label"], @"").UTF8String, BKCLIString(archiveInfo[@"id"], @"").UTF8String);
    printf("Mode: %s\n", dryRun ? "dry run (no changes made)" : "restore");
    printf("Packages to install (%lu):\n", (unsigned long)toInstall.count);
    for (id pkg in toInstall) printf("  %s\n", [pkg description].UTF8String ?: "?");
    printf("Already installed (%lu)\n", (unsigned long)present.count);
    printf("APT sources to add (%lu):\n", (unsigned long)sourcesToAdd.count);
    for (id source in sourcesToAdd) printf("  %s\n", [source description].UTF8String ?: "?");
    printf("Preferences to restore (%lu):\n", (unsigned long)settingsToRestore.count);
    for (NSDictionary *entry in settingsToRestore) {
        if (![entry isKindOfClass:[NSDictionary class]]) continue;
        printf("  %s%s\n", BKCLIString(entry[@"archivePath"], @"?").UTF8String,
               [entry[@"sensitive"] boolValue] ? " [sensitive]" : "");
    }
    if (skipped.count) {
        printf("Preferences skipped (%lu):\n", (unsigned long)skipped.count);
        for (NSDictionary *entry in skipped) {
            if (![entry isKindOfClass:[NSDictionary class]]) continue;
            printf("  %s: %s\n", BKCLIString(entry[@"archivePath"], @"?").UTF8String, BKCLIString(entry[@"reason"], @"unavailable").UTF8String);
        }
    }
    if (!dryRun) {
        NSArray *installed = [report[@"installed"] isKindOfClass:[NSArray class]] ? report[@"installed"] : @[];
        NSArray *restored = [report[@"restoredSettings"] isKindOfClass:[NSArray class]] ? report[@"restoredSettings"] : @[];
        NSArray *sourcesAdded = [report[@"sourcesAdded"] isKindOfClass:[NSArray class]] ? report[@"sourcesAdded"] : @[];
        NSArray *failedPackages = [report[@"failedPackages"] isKindOfClass:[NSArray class]] ? report[@"failedPackages"] : @[];
        NSArray *failedSettings = [report[@"failedSettings"] isKindOfClass:[NSArray class]] ? report[@"failedSettings"] : @[];
        printf("Installed %lu package(s), restored %lu preference(s), added %lu source(s).\n",
               (unsigned long)installed.count, (unsigned long)restored.count, (unsigned long)sourcesAdded.count);
        if (failedPackages.count) printf("Failed packages: %s\n", [failedPackages componentsJoinedByString:@", "].UTF8String ?: "");
        for (NSDictionary *entry in failedSettings) {
            if (![entry isKindOfClass:[NSDictionary class]]) continue;
            printf("Failed preference %s: %s\n", BKCLIString(entry[@"archivePath"], @"?").UTF8String, BKCLIString(entry[@"error"], @"unknown error").UTF8String);
        }
        if ([report[@"snapshotId"] isKindOfClass:[NSString class]]) printf("Snapshot: %s\n", [report[@"snapshotId"] UTF8String]);
    }
    NSArray *warnings = [report[@"warnings"] isKindOfClass:[NSArray class]] ? report[@"warnings"] : @[];
    for (id warning in warnings) if ([warning isKindOfClass:[NSString class]]) printf("Warning: %s\n", [(NSString *)warning UTF8String]);
    NSArray *errors = [report[@"errors"] isKindOfClass:[NSArray class]] ? report[@"errors"] : @[];
    for (id error in errors) if ([error isKindOfClass:[NSString class]]) fprintf(stderr, "Error: %s\n", [(NSString *)error UTF8String]);
    if (!ok && errors.count == 0) {
        fprintf(stderr, "Error: %s\n", BKCLIString(report[@"error"], failure ?: @"Restore failed.").UTF8String);
    }
    if (!dryRun && [report[@"respringRecommended"] boolValue]) {
        printf("A respring is recommended. Run 'backked-cli respring' when ready.\n");
    }
    return ok ? 0 : 1;
}

static int BKCLIDelete(NSArray<NSString *> *args) {
    if (args.count != 1) {
        fprintf(stderr, "delete requires exactly one saved backup file name.\n");
        return 2;
    }
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block BOOL ok = NO;
    __block NSString *failure = nil;
    [[BKDaemonClient sharedClient] deleteArchiveNamed:args[0] reply:^(BOOL replyOk, NSString *errorMessage) {
        ok = replyOk; failure = errorMessage;
        dispatch_semaphore_signal(sem);
    }];
    if (!BKCLIWait(sem, 20.0)) failure = @"Timed out deleting the backup.";
    if (!ok) {
        fprintf(stderr, "%s\n", BKCLIDaemonError(failure).UTF8String);
        return 1;
    }
    printf("Deleted %s\n", args[0].UTF8String);
    return 0;
}

static int BKCLIRespring(void) {
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block BOOL ok = NO;
    __block NSString *failure = nil;
    [[BKDaemonClient sharedClient] respringWithReply:^(BOOL replyOk, NSString *errorMessage) {
        ok = replyOk; failure = errorMessage;
        dispatch_semaphore_signal(sem);
    }];
    if (!BKCLIWait(sem, 20.0)) failure = @"Timed out waiting to respring.";
    if (!ok) {
        fprintf(stderr, "%s\n", BKCLIDaemonError(failure).UTF8String);
        return 1;
    }
    printf("Respring requested.\n");
    return 0;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSArray<NSString *> *args = [[NSProcessInfo processInfo].arguments subarrayWithRange:NSMakeRange(1, argc > 1 ? (NSUInteger)argc - 1 : 0)];
        if (args.count == 0 || [args[0] isEqualToString:@"help"] || [args[0] isEqualToString:@"--help"] || [args[0] isEqualToString:@"-h"]) {
            BKCLIUsage(args.count == 0 ? stderr : stdout);
            return args.count == 0 ? 2 : 0;
        }
        NSString *command = args[0];
        NSArray<NSString *> *rest = [args subarrayWithRange:NSMakeRange(1, args.count - 1)];
        BOOL jsonOutput = [rest containsObject:@"--json"];
        if ([command isEqualToString:@"ping"]) return BKCLIPing(jsonOutput);
        if ([command isEqualToString:@"scan"]) return BKCLIScan(jsonOutput);
        if ([command isEqualToString:@"list"]) return BKCLIList(jsonOutput);
        if ([command isEqualToString:@"export"]) return BKCLIExport(rest);
        if ([command isEqualToString:@"inspect"]) return BKCLIInspect(rest);
        if ([command isEqualToString:@"restore"]) return BKCLIRestore(rest);
        if ([command isEqualToString:@"delete"]) return BKCLIDelete(rest);
        if ([command isEqualToString:@"respring"]) return BKCLIRespring();
        fprintf(stderr, "Unknown command: %s\n\n", command.UTF8String);
        BKCLIUsage(stderr);
        return 2;
    }
}
