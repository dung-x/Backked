#import "BKRestoreEngine.h"
#import "BKPreferences.h"
#import "BKTask.h"

#import "bk_archive.h"
#import "bk_dpkg.h"
#import "bk_sources.h"
#import "bk_util.h"

#import <errno.h>
#import <string.h>
#import <strings.h>
#import <sys/stat.h>
#import <unistd.h>

static NSString *const BKRestoreErrorDomain = @"com.backked.restore";

static NSString *BKRSFromC(const char *s) {
    if (!s) return @"";
    NSString *str = [NSString stringWithUTF8String:s];
    return str ?: @"";
}

static NSString *BKRSNextISO8601(void) {
    char *value = bk_now_iso8601();
    NSString *str = value ? [NSString stringWithUTF8String:value] : @"";
    free(value);
    return str ?: @"";
}

static NSString *BKRSOutputTail(NSString *output, NSUInteger maxLength) {
    if (output.length <= maxLength) return output ?: @"";
    return [@"…" stringByAppendingString:[output substringFromIndex:output.length - maxLength]];
}

static BOOL BKRSBoolOption(NSDictionary *options, NSString *key, BOOL fallback) {
    id value = options[key];
    return [value isKindOfClass:[NSNumber class]] ? [value boolValue] : fallback;
}

static int BKRSCollectInstalled(const bk_pkg *pkg, void *ctx) {
    NSMutableDictionary<NSString *, NSString *> *map = (__bridge NSMutableDictionary<NSString *, NSString *> *)ctx;
    if (pkg->package && pkg->version) {
        map[BKRSFromC(pkg->package)] = BKRSFromC(pkg->version);
    }
    return 0;
}

static NSString *BKRSNewSnapshotIdentifier(void) {
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *stamp = [formatter stringFromDate:[NSDate date]];
    NSString *uuid = [[NSUUID UUID] UUIDString];
    return [NSString stringWithFormat:@"%@-%@", stamp, [uuid substringToIndex:8]];
}

static BOOL BKRSPathIsInside(NSString *path, NSString *directory) {
    if (path.length == 0 || directory.length == 0) return NO;
    NSString *stdPath = path.stringByStandardizingPath;
    NSString *stdDir = directory.stringByStandardizingPath;
    if (![stdPath hasPrefix:stdDir]) return NO;
    if (stdPath.length == stdDir.length) return NO;
    if (![stdDir hasSuffix:@"/"]) stdDir = [stdDir stringByAppendingString:@"/"];
    return [stdPath hasPrefix:stdDir];
}

static BOOL BKRSWriteDataAtomically(NSData *data, NSString *path, mode_t mode, NSError **error) {
    NSString *dir = path.stringByDeletingLastPathComponent;
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @(0700) } error:error]) return NO;
    NSString *temp = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@".%@.tmp-%@", path.lastPathComponent, [[NSUUID UUID] UUIDString]]];
    if (![data writeToFile:temp options:NSDataWritingAtomic error:error]) return NO;
    chmod(temp.fileSystemRepresentation, mode);
    if (rename(temp.fileSystemRepresentation, path.fileSystemRepresentation) != 0) {
        int saved = errno;
        [fm removeItemAtPath:temp error:nil];
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:saved userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Could not replace %@: %s", path.lastPathComponent, strerror(saved)] }];
        return NO;
    }
    return YES;
}

@interface BKRestoreEngine ()
@property (nonatomic, strong) BKLayout *layout;
@end

@implementation BKRestoreEngine

- (instancetype)initWithLayout:(BKLayout *)layout {
    self = [super init];
    if (self) _layout = layout;
    return self;
}

- (NSDictionary<NSString *, NSString *> *)installedVersionMapWithError:(NSString **)errorMessage {
    NSMutableDictionary<NSString *, NSString *> *map = [NSMutableDictionary dictionary];
    NSString *statusPath = self.layout.dpkgStatusPath;
    NSData *data = [NSData dataWithContentsOfFile:statusPath options:NSDataReadingMappedIfSafe error:nil];
    if (!data) {
        /* A missing dpkg database means nothing is installed yet; treat as empty. */
        return map;
    }
    if (data.length > 32u * 1024u * 1024u) {
        if (errorMessage) *errorMessage = @"The dpkg status database is too large to inspect.";
        return nil;
    }
    char *cError = NULL;
    if (bk_dpkg_parse(data.bytes, data.length, BKRSCollectInstalled, (__bridge void *)map, &cError) != 0) {
        if (errorMessage) *errorMessage = cError ? [NSString stringWithUTF8String:cError] : @"Could not parse the dpkg status database.";
        free(cError);
        return nil;
    }
    return map;
}

- (NSArray<NSString *> *)canonicalSourceLinesInArchive:(bk_archive *)archive
                                             warnings:(NSMutableArray<NSString *> *)warnings
                                   sourceObjectsOut:(NSMutableArray<NSDictionary *> *)sourceObjectsOut {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    if (!archive) return lines;
    NSString *manifestJSON = BKRSFromC(bk_archive_manifest_json(archive));
    NSData *jsonData = [manifestJSON dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *manifest = jsonData ? [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:nil] : nil;
    NSArray *sources = [manifest isKindOfClass:[NSDictionary class]] && [manifest[@"sources"] isKindOfClass:[NSArray class]] ? manifest[@"sources"] : @[];
    for (id item in sources) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *entry = (NSDictionary *)item;
        NSString *type = [entry[@"type"] isKindOfClass:[NSString class]] ? entry[@"type"] : @"deb";
        NSString *uri = [entry[@"uri"] isKindOfClass:[NSString class]] ? entry[@"uri"] : @"";
        NSString *suite = [entry[@"suite"] isKindOfClass:[NSString class]] ? entry[@"suite"] : @"";
        NSString *options = [entry[@"options"] isKindOfClass:[NSString class]] ? entry[@"options"] : nil;
        NSArray *components = [entry[@"components"] isKindOfClass:[NSArray class]] ? entry[@"components"] : @[];
        bk_source src;
        memset(&src, 0, sizeof(src));
        src.type = (char *)type.UTF8String;
        src.uri = (char *)uri.UTF8String;
        src.suite = (char *)suite.UTF8String;
        src.options = options.length ? (char *)options.UTF8String : NULL;
        char **compPtrs = components.count ? calloc(components.count, sizeof(char *)) : NULL;
        size_t compCount = 0;
        for (id comp in components) {
            if (![comp isKindOfClass:[NSString class]] || ![(NSString *)comp length] || !compPtrs) continue;
            compPtrs[compCount++] = (char *)[(NSString *)comp UTF8String];
        }
        src.components = compPtrs;
        src.component_count = compCount;
        if (!bk_source_is_safe(&src)) {
            [warnings addObject:[NSString stringWithFormat:@"Skipped unsafe source entry for %@.", uri]];
            free(compPtrs);
            continue;
        }
        char *lineC = bk_source_to_string(&src);
        free(compPtrs);
        if (!lineC) continue;
        NSString *line = [BKRSFromC(lineC) stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
        free(lineC);
        if (line.length == 0) continue;
        [lines addObject:line];
        [sourceObjectsOut addObject:@{
            @"type": type,
            @"uri": uri,
            @"suite": suite,
            @"components": components,
            @"text": line,
        }];
    }
    return lines;
}

- (NSSet<NSString *> *)currentSourceLinesWithWarnings:(NSMutableArray<NSString *> *)warnings {
    NSMutableSet<NSString *> *set = [NSMutableSet set];
    for (NSString *file in self.layout.sourceFiles) {
        NSData *data = [NSData dataWithContentsOfFile:file options:NSDataReadingMappedIfSafe error:nil];
        if (!data || data.length > 2u * 1024u * 1024u) continue;
        bk_source_list list;
        memset(&list, 0, sizeof(list));
        char *cError = NULL;
        if (bk_sources_parse(data.bytes, data.length, &list, &cError) != 0) {
            [warnings addObject:[NSString stringWithFormat:@"Could not parse source file %@; some sources may be added again.", file.lastPathComponent]];
            free(cError);
            continue;
        }
        for (size_t i = 0; i < list.len; i++) {
            char *lineC = bk_source_to_string(&list.items[i]);
            if (!lineC) continue;
            NSString *line = [BKRSFromC(lineC) stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
            free(lineC);
            if (line.length) [set addObject:line];
        }
        bk_source_list_free(&list);
    }
    return set;
}

- (nullable NSString *)resolveSettingTarget:(const bk_archive_setting *)setting
                                     reason:(NSString **)reasonOut {
    NSString *domain = BKRSFromC(setting->domain);
    NSString *kind = BKRSFromC(setting->kind);
    if ([kind isEqualToString:@"tweak-prefs"]) {
        NSString *base = self.layout.tweakPreferencesTargetDirectory;
        NSString *target = [base stringByAppendingPathComponent:[domain stringByAppendingString:@".plist"]];
        if (!BKRSPathIsInside(target, base)) {
            if (reasonOut) *reasonOut = @"Preference target escaped the preference directory.";
            return nil;
        }
        return target;
    }
    if ([kind isEqualToString:@"app-group"]) {
        NSString *group = setting->group_id ? BKRSFromC(setting->group_id) : @"";
        NSError *error = nil;
        NSString *target = [self.layout preferencePathForAppGroup:group domain:domain error:&error];
        if (!target) {
            if (reasonOut) *reasonOut = error.localizedDescription ?: @"App Group container is not installed.";
            return nil;
        }
        if (!BKRSPathIsInside(target, self.layout.appGroupsBaseDirectory)) {
            if (reasonOut) *reasonOut = @"App Group target escaped the App Group directory.";
            return nil;
        }
        return target;
    }
    if (reasonOut) *reasonOut = @"Unsupported setting kind.";
    return nil;
}

- (nullable NSString *)createSnapshotForArchiveInfo:(NSDictionary *)archiveInfo
                                     settingsToWrite:(NSArray<NSDictionary *> *)settingsToWrite
                                        willingSources:(BOOL)willModifySources
                                          sourceLines:(NSArray<NSString *> *)sourceLines
                                        manifestOut:(NSDictionary * __autoreleasing *)snapshotManifestOut
                                              error:(NSString **)errorMessage {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *snapshotId = BKRSNewSnapshotIdentifier();
    NSString *root = self.layout.restoreSnapshotsDirectory;
    NSString *snapshotDir = [root stringByAppendingPathComponent:snapshotId];
    NSError *error = nil;
    if (![fm createDirectoryAtPath:snapshotDir withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @(0700) } error:&error]) {
        if (errorMessage) *errorMessage = error.localizedDescription ?: @"Could not create the restore snapshot.";
        return nil;
    }
    NSMutableDictionary *snapshot = [@{
        @"id": snapshotId,
        @"createdAt": BKRSNextISO8601(),
        @"archive": archiveInfo ?: @{},
        @"sources": @[],
        @"settings": @[],
    } mutableCopy];

    if (willModifySources) {
        NSMutableArray *sourceSnapshots = [NSMutableArray array];
        NSUInteger index = 0;
        NSMutableArray<NSString *> *sourceFiles = [self.layout.sourceFiles mutableCopy];
        NSString *restoreList = [self.layout.sourcesDirectory stringByAppendingPathComponent:@"backked-restore.list"];
        if ([fm fileExistsAtPath:restoreList] && ![sourceFiles containsObject:restoreList]) [sourceFiles addObject:restoreList];
        for (NSString *sourcePath in sourceFiles) {
            if (![fm fileExistsAtPath:sourcePath]) continue;
            NSString *name = [NSString stringWithFormat:@"%02lu-%@", (unsigned long)index++, sourcePath.lastPathComponent];
            NSString *relative = [@"sources" stringByAppendingPathComponent:name];
            NSString *dest = [snapshotDir stringByAppendingPathComponent:relative];
            if (![fm copyItemAtPath:sourcePath toPath:dest error:&error]) {
                if (errorMessage) *errorMessage = [NSString stringWithFormat:@"Could not snapshot %@: %@", sourcePath.lastPathComponent, error.localizedDescription];
                return nil;
            }
            [sourceSnapshots addObject:@{ @"originalPath": sourcePath, @"snapshotPath": relative }];
        }
        snapshot[@"sources"] = sourceSnapshots;
        snapshot[@"sourcesWillBeAdded"] = sourceLines ?: @[];
    }

    if (settingsToWrite.count) {
        NSMutableArray *settingSnapshots = [NSMutableArray array];
        for (NSDictionary *work in settingsToWrite) {
            NSString *archivePath = work[@"archivePath"];
            NSString *target = work[@"targetPath"];
            NSMutableDictionary *record = [@{ @"archivePath": archivePath, @"domain": work[@"domain"], @"targetPath": target, @"existed": @NO } mutableCopy];
            if ([fm fileExistsAtPath:target]) {
                NSString *relative = [@"settings" stringByAppendingPathComponent:archivePath];
                NSString *dest = [snapshotDir stringByAppendingPathComponent:relative];
                if (![fm createDirectoryAtPath:[dest stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @(0700) } error:&error] ||
                    ![fm copyItemAtPath:target toPath:dest error:&error]) {
                    if (errorMessage) *errorMessage = [NSString stringWithFormat:@"Could not snapshot %@: %@", archivePath, error.localizedDescription];
                    return nil;
                }
                record[@"existed"] = @YES;
                record[@"snapshotPath"] = relative;
            }
            [settingSnapshots addObject:record];
        }
        snapshot[@"settings"] = settingSnapshots;
    }

    NSData *meta = [NSJSONSerialization dataWithJSONObject:snapshot options:NSJSONWritingPrettyPrinted error:nil];
    if (meta) [meta writeToFile:[snapshotDir stringByAppendingPathComponent:@"manifest.json"] atomically:YES];
    if (snapshotManifestOut) *snapshotManifestOut = snapshot;
    return snapshotId;
}

- (NSDictionary<NSString *, id> *)restoreArchiveData:(NSData *)archiveData
                                             options:(NSDictionary<NSString *, id> *)options {
    options = [options isKindOfClass:[NSDictionary class]] ? options : @{};
    BOOL dryRun = BKRSBoolOption(options, @"dryRun", NO);
    BOOL restorePackages = BKRSBoolOption(options, @"restorePackages", YES);
    BOOL restoreSettings = BKRSBoolOption(options, @"restoreSettings", YES);
    BOOL installMissingSources = BKRSBoolOption(options, @"installMissingSources", YES);
    BOOL takeSnapshot = BKRSBoolOption(options, @"snapshot", YES);

    NSMutableArray<NSString *> *errors = [NSMutableArray array];
    NSMutableArray<NSString *> *warnings = [NSMutableArray array];
    NSMutableDictionary *plan = [@{
        @"packagesToInstall": @[],
        @"packagesPresent": @[],
        @"sourcesToAdd": @[],
        @"settingsToRestore": @[],
        @"settingsSkipped": @[],
        @"warnings": warnings,
    } mutableCopy];
    NSMutableDictionary *report = [@{
        @"ok": @NO,
        @"dryRun": @(dryRun),
        @"archive": @{},
        @"plan": plan,
        @"installed": @[],
        @"failedPackages": @[],
        @"restoredSettings": @[],
        @"failedSettings": @[],
        @"sourcesAdded": @[],
        @"errors": errors,
        @"warnings": warnings,
        @"respringRecommended": @NO,
    } mutableCopy];

    if (![archiveData isKindOfClass:[NSData class]] || archiveData.length == 0) {
        [errors addObject:@"No archive data was supplied."];
        report[@"error"] = errors.lastObject;
        return report;
    }
    if (archiveData.length > 160u * 1024u * 1024u) {
        [errors addObject:@"The archive exceeds the supported size."];
        report[@"error"] = errors.lastObject;
        return report;
    }
    if (!dryRun && geteuid() != 0) {
        [errors addObject:@"Restores must be performed by the Backked helper service."];
        report[@"error"] = errors.lastObject;
        return report;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tempDir = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"BackkedRestore-" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
    NSError *fmError = nil;
    if (![fm createDirectoryAtPath:tempDir withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @(0700) } error:&fmError]) {
        [errors addObject:fmError.localizedDescription ?: @"Could not create a temporary directory."];
        report[@"error"] = errors.lastObject;
        return report;
    }
    NSString *tempArchive = [tempDir stringByAppendingPathComponent:@"archive.backked"];
    if (![archiveData writeToFile:tempArchive options:NSDataWritingAtomic error:&fmError]) {
        [errors addObject:fmError.localizedDescription ?: @"Could not stage the archive for validation."];
        report[@"error"] = errors.lastObject;
        [fm removeItemAtPath:tempDir error:nil];
        return report;
    }

    char *cError = NULL;
    bk_archive *archive = bk_archive_open(tempArchive.fileSystemRepresentation, &cError);
    if (!archive) {
        NSString *message = cError ? [NSString stringWithUTF8String:cError] : @"Invalid backup archive.";
        free(cError);
        [errors addObject:[NSString stringWithFormat:@"Invalid backup archive: %@", message ?: @"unknown error"]];
        report[@"error"] = errors.lastObject;
        [fm removeItemAtPath:tempDir error:nil];
        return report;
    }

    NSString *archiveId = BKRSFromC(bk_archive_string(archive, "id"));
    NSString *archiveLabel = BKRSFromC(bk_archive_string(archive, "label"));
    NSString *archiveLayout = BKRSFromC(bk_archive_string(archive, "layout"));
    NSString *archiveIOS = BKRSFromC(bk_archive_string(archive, "ios"));
    NSString *archiveArch = BKRSFromC(bk_archive_string(archive, "arch"));
    NSDictionary *archiveInfo = @{
        @"id": archiveId,
        @"label": archiveLabel,
        @"layout": archiveLayout,
        @"ios": archiveIOS,
        @"arch": archiveArch,
        @"packageCount": @(bk_archive_package_count(archive)),
        @"settingCount": @(bk_archive_setting_count(archive)),
    };
    report[@"archive"] = archiveInfo;
    if (archiveLayout.length && ![archiveLayout isEqualToString:self.layout.schemeName]) {
        [warnings addObject:[NSString stringWithFormat:@"Backup was made on %@ but this device uses %@; preferences will be restored to the active layout.", archiveLayout, self.layout.schemeName]];
    }

    /* ---- Package plan ---- */
    NSString *installedError = nil;
    NSDictionary<NSString *, NSString *> *installed = [self installedVersionMapWithError:&installedError];
    if (!installed) {
        [errors addObject:installedError ?: @"Could not inspect installed packages."];
        report[@"error"] = errors.lastObject;
        bk_archive_free(archive);
        [fm removeItemAtPath:tempDir error:nil];
        return report;
    }
    NSMutableArray<NSString *> *packagesToInstall = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *packagesPresent = [NSMutableArray array];
    for (size_t i = 0; i < bk_archive_package_count(archive); i++) {
        const bk_archive_package *pkg = bk_archive_package_at(archive, i);
        if (!pkg || !pkg->name) continue;
        if (pkg->selected == false) continue;
        NSString *identifier = BKRSFromC(pkg->name);
        NSString *archivedVersion = BKRSFromC(pkg->version);
        NSString *installedVersion = installed[identifier];
        if (installedVersion) {
            [packagesPresent addObject:@{
                @"id": identifier,
                @"version": installedVersion,
                @"archivedVersion": archivedVersion,
            }];
        } else {
            [packagesToInstall addObject:identifier];
        }
    }
    plan[@"packagesToInstall"] = packagesToInstall;
    plan[@"packagesPresent"] = packagesPresent;

    /* ---- Source plan ---- */
    NSMutableArray<NSDictionary *> *archiveSourceObjects = [NSMutableArray array];
    NSArray<NSString *> *archiveSourceLines = [self canonicalSourceLinesInArchive:archive warnings:warnings sourceObjectsOut:archiveSourceObjects];
    NSSet<NSString *> *currentLines = [self currentSourceLinesWithWarnings:warnings];
    NSMutableArray<NSString *> *sourcesToAdd = [NSMutableArray array];
    NSMutableSet<NSString *> *seenMissing = [NSMutableSet set];
    for (NSString *line in archiveSourceLines) {
        if ([currentLines containsObject:line] || [seenMissing containsObject:line]) continue;
        [seenMissing addObject:line];
        [sourcesToAdd addObject:line];
    }
    plan[@"sourcesToAdd"] = sourcesToAdd;

    /* ---- Setting plan ---- */
    id requestedPaths = options[@"settingPaths"];
    NSSet<NSString *> *allowedSettingPaths = [requestedPaths isKindOfClass:[NSArray class]] ? [NSSet setWithArray:(NSArray *)requestedPaths] : nil;
    NSMutableArray<NSDictionary *> *publicSettingsToRestore = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *publicSettingsSkipped = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *workSettings = [NSMutableArray array];
    for (size_t i = 0; i < bk_archive_setting_count(archive); i++) {
        const bk_archive_setting *setting = bk_archive_setting_at(archive, i);
        if (!setting || !setting->archive_path) continue;
        NSString *archivePath = BKRSFromC(setting->archive_path);
        if (allowedSettingPaths && ![allowedSettingPaths containsObject:archivePath]) continue;
        if (!setting->selected) {
            [publicSettingsSkipped addObject:@{ @"archivePath": archivePath, @"reason": @"Not selected when the backup was created." }];
            continue;
        }
        NSString *reason = nil;
        NSString *targetPath = [self resolveSettingTarget:setting reason:&reason];
        if (!targetPath) {
            [publicSettingsSkipped addObject:@{ @"archivePath": archivePath, @"reason": reason ?: @"Unavailable on this device." }];
            [warnings addObject:[NSString stringWithFormat:@"Skipped %@: %@", archivePath, reason ?: @"unavailable"]];
            continue;
        }
        NSMutableDictionary *publicEntry = [@{
            @"archivePath": archivePath,
            @"domain": BKRSFromC(setting->domain),
            @"kind": BKRSFromC(setting->kind),
            @"sensitive": @(setting->sensitive),
        } mutableCopy];
        if (setting->group_id) publicEntry[@"groupId"] = BKRSFromC(setting->group_id);
        if (setting->matched_package) publicEntry[@"matchedPackage"] = BKRSFromC(setting->matched_package);
        if (setting->sensitive) {
            [warnings addObject:[NSString stringWithFormat:@"%@ looks sensitive (contains credential-like keys).", archivePath]];
        }
        [publicSettingsToRestore addObject:publicEntry];
        [workSettings addObject:@{
            @"archivePath": archivePath,
            @"targetPath": targetPath,
            @"domain": BKRSFromC(setting->domain),
            @"kind": BKRSFromC(setting->kind),
            @"sensitive": @(setting->sensitive),
            @"index": @(i),
        }];
    }
    plan[@"settingsToRestore"] = publicSettingsToRestore;
    plan[@"settingsSkipped"] = publicSettingsSkipped;

    if (dryRun) {
        report[@"ok"] = @YES;
        bk_archive_free(archive);
        [fm removeItemAtPath:tempDir error:nil];
        return report;
    }

    /* ---- Snapshot before mutating anything ---- */
    BOOL willModifySources = (installMissingSources && sourcesToAdd.count > 0);
    BOOL willModifyPackages = (restorePackages && packagesToInstall.count > 0);
    BOOL willModifySettings = (restoreSettings && workSettings.count > 0);
    BOOL willModify = willModifySources || willModifySettings;
    NSString *snapshotId = nil;
    if (takeSnapshot && willModify) {
        NSString *snapshotError = nil;
        NSDictionary *snapshotManifest = nil;
        snapshotId = [self createSnapshotForArchiveInfo:archiveInfo
                                       settingsToWrite:(willModifySettings ? workSettings : @[])
                                          willingSources:willModifySources
                                            sourceLines:(willModifySources ? sourcesToAdd : @[])
                                          manifestOut:&snapshotManifest
                                                error:&snapshotError];
        if (!snapshotId) {
            [errors addObject:snapshotError ?: @"Could not create a restore snapshot; nothing was changed."];
            report[@"error"] = errors.lastObject;
            report[@"ok"] = @NO;
            bk_archive_free(archive);
            [fm removeItemAtPath:tempDir error:nil];
            return report;
        }
        report[@"snapshotId"] = snapshotId;
        report[@"snapshotPath"] = [self.layout.restoreSnapshotsDirectory stringByAppendingPathComponent:snapshotId];
    }

    /* ---- Sources ---- */
    NSMutableArray<NSString *> *sourcesAdded = [NSMutableArray array];
    NSString *sourcesAddError = nil;
    if (willModifySources) {
        NSString *dir = self.layout.sourcesDirectory;
        NSError *error = nil;
        if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @(0755) } error:&error]) {
            sourcesAddError = error.localizedDescription ?: @"Could not create the APT sources directory.";
        } else {
            NSString *fileName = [NSString stringWithFormat:@"backked-restore-%@.list", snapshotId ?: BKRSNewSnapshotIdentifier()];
            NSString *path = [dir stringByAppendingPathComponent:fileName];
            NSMutableString *content = [NSMutableString stringWithFormat:@"# Added by Backked restore %@\n", BKRSNextISO8601()];
            for (NSString *line in sourcesToAdd) [content appendFormat:@"%@\n", line];
            NSData *data = [content dataUsingEncoding:NSUTF8StringEncoding];
            if (!BKRSWriteDataAtomically(data, path, 0644, &error)) {
                sourcesAddError = error.localizedDescription ?: @"Could not write the APT source file.";
            } else {
                chmod(path.fileSystemRepresentation, 0644);
                for (NSString *line in sourcesToAdd) [sourcesAdded addObject:line];
                report[@"sourcesFile"] = path;
            }
        }
        if (sourcesAddError) {
            [errors addObject:sourcesAddError];
            [warnings addObject:@"APT sources were not added; package installation may fail if the needed repositories are missing."];
        }
    }
    report[@"sourcesAdded"] = sourcesAdded;

    /* ---- APT update + package installation ---- */
    NSMutableArray<NSString *> *installedNow = [NSMutableArray array];
    NSMutableArray<NSString *> *failedPackages = [NSMutableArray array];
    BOOL aptUpdateFailed = NO;
    if (willModifyPackages) {
        if (sourcesAdded.count > 0) {
            BKTaskResult *updateResult = [BKTask runAptGet:@[@"update"] layout:self.layout];
            NSDictionary *updateInfo = @{
                @"ran": @(updateResult.launched),
                @"exitCode": @(updateResult.exitCode),
                @"output": BKRSOutputTail(updateResult.output, 4000),
            };
            report[@"aptUpdate"] = updateInfo;
            if (!updateResult.succeeded) {
                aptUpdateFailed = YES;
                [warnings addObject:[NSString stringWithFormat:@"apt-get update failed%@; continuing with existing package lists.", updateResult.launchError.length ? [@": " stringByAppendingString:updateResult.launchError] : [NSString stringWithFormat:@" (exit %d)", updateResult.exitCode]]];
            }
        }
        NSMutableArray<NSString *> *arguments = [NSMutableArray arrayWithObjects:@"install", @"-y", nil];
        [arguments addObjectsFromArray:packagesToInstall];
        BKTaskResult *installResult = [BKTask runAptGet:arguments layout:self.layout];
        report[@"aptInstall"] = @{
            @"ran": @(installResult.launched),
            @"exitCode": @(installResult.exitCode),
            @"output": BKRSOutputTail(installResult.output, 8000),
        };
        if (installResult.succeeded) {
            [installedNow addObjectsFromArray:packagesToInstall];
        } else {
            [failedPackages addObjectsFromArray:packagesToInstall];
            NSString *message = installResult.launchError.length ? installResult.launchError : [NSString stringWithFormat:@"apt-get install failed (exit %d).", installResult.exitCode];
            [errors addObject:message];
        }
    }
    report[@"installed"] = installedNow;
    report[@"failedPackages"] = failedPackages;

    /* ---- Settings ---- */
    NSMutableArray<NSString *> *restoredSettings = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *failedSettings = [NSMutableArray array];
    if (willModifySettings) {
        for (NSDictionary *work in workSettings) {
            @autoreleasepool {
                NSString *archivePath = work[@"archivePath"];
                uint64_t index = [work[@"index"] unsignedLongLongValue];
                const bk_archive_setting *setting = bk_archive_setting_at(archive, (size_t)index);
                if (!setting) continue;
                void *blob = NULL;
                size_t blobLen = 0;
                char *readError = NULL;
                if (bk_archive_read_entry(archive, archivePath.UTF8String, 4u * 1024u * 1024u, &blob, &blobLen, &readError) != 0) {
                    NSString *message = readError ? [NSString stringWithUTF8String:readError] : @"Could not read setting blob.";
                    free(readError);
                    [failedSettings addObject:@{ @"archivePath": archivePath, @"error": message ?: @"unreadable" }];
                    continue;
                }
                char got[65];
                bk_sha256_hex(blob, blobLen, got);
                if (blobLen != setting->size || strcasecmp(got, setting->sha256 ?: "") != 0) {
                    free(blob);
                    [failedSettings addObject:@{ @"archivePath": archivePath, @"error": @"Checksum changed after validation." }];
                    continue;
                }
                NSData *data = [NSData dataWithBytesNoCopy:blob length:blobLen freeWhenDone:YES];
                if (![BKPreferences isValidPreferencePlistData:data]) {
                    [failedSettings addObject:@{ @"archivePath": archivePath, @"error": @"Not a valid preference property list." }];
                    continue;
                }
                NSString *target = work[@"targetPath"];
                NSError *writeError = nil;
                if (![BKPreferences writePlistData:data toPath:target uid:501 gid:501 error:&writeError]) {
                    [failedSettings addObject:@{ @"archivePath": archivePath, @"error": writeError.localizedDescription ?: @"Could not write preference file." }];
                    continue;
                }
                [restoredSettings addObject:archivePath];
            }
        }
        if (restoredSettings.count > 0) {
            [BKPreferences notifyPreferencesChangedWithKillallPath:self.layout.killallPath];
        }
    }
    report[@"restoredSettings"] = restoredSettings;
    report[@"failedSettings"] = failedSettings;
    if (failedSettings.count) {
        [errors addObject:[NSString stringWithFormat:@"%lu preference file(s) could not be restored.", (unsigned long)failedSettings.count]];
    }
    if (sourcesAddError && willModifyPackages) {
        /* already noted in errors/warnings above */
    }

    BOOL ok = (failedPackages.count == 0 && failedSettings.count == 0 && sourcesAddError == nil);
    report[@"ok"] = @(ok);
    report[@"partial"] = @(warnings.count > 0 || publicSettingsSkipped.count > 0 || aptUpdateFailed);
    report[@"respringRecommended"] = @(restoredSettings.count > 0 || installedNow.count > 0);
    if (!ok) {
        NSMutableArray<NSString *> *summaries = [NSMutableArray array];
        if (failedPackages.count) [summaries addObject:[NSString stringWithFormat:@"%lu package(s) failed to install", (unsigned long)failedPackages.count]];
        if (failedSettings.count) [summaries addObject:[NSString stringWithFormat:@"%lu preference file(s) failed to restore", (unsigned long)failedSettings.count]];
        if (sourcesAddError) [summaries addObject:@"APT sources could not be added"];
        report[@"error"] = [summaries componentsJoinedByString:@"; "];
    }

    bk_archive_free(archive);
    [fm removeItemAtPath:tempDir error:nil];
    return report;
}

@end
