#import "BKBackupService.h"
#import "BKPreferences.h"

#import "bk_archive.h"
#import "bk_dpkg.h"
#import "bk_json.h"
#import "bk_sources.h"
#import "bk_util.h"

#import <sys/stat.h>
#import <sys/sysctl.h>

NSString *const BKBackupPackagesKey = @"packages";
NSString *const BKBackupSettingsKey = @"settings";
NSString *const BKBackupSourcesKey = @"sources";
NSString *const BKBackupWarningsKey = @"warnings";

@interface BKInstalledPackage : NSObject
@property (nonatomic, copy) NSString *identifier;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy) NSString *architecture;
@property (nonatomic, copy) NSString *role;
@property (nonatomic, copy) NSString *sourceDescription;
@property (nonatomic, assign) BOOL manual;
@property (nonatomic, assign) BOOL ownsInjection;
@property (nonatomic, assign) BOOL candidate;
@end
@implementation BKInstalledPackage
@end

@interface BKBackupService ()
@property (nonatomic, strong) BKLayout *layout;
@end

static NSError *BKMakeError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:BKBackkedErrorDomain code:code userInfo:@{ NSLocalizedDescriptionKey: message ?: @"Unknown error" }];
}

static NSError *BKTakeCError(char *cError, NSInteger code, NSString *fallback) {
    NSString *message = cError ? [NSString stringWithUTF8String:cError] : fallback;
    free(cError);
    return BKMakeError(code, message ?: fallback);
}

static NSString *BKStringFromC(const char *s) {
    if (!s) return @"";
    NSString *str = [NSString stringWithUTF8String:s];
    return str ?: @"";
}

static NSData *BKReadFileData(NSString *path, NSUInteger maxLength, NSError **error) {
    char *data = NULL;
    size_t len = 0;
    char *cError = NULL;
    if (bk_read_file(path.fileSystemRepresentation, maxLength, &data, &len, &cError) != 0) {
        if (error) *error = BKTakeCError(cError, 2, [NSString stringWithFormat:@"Could not read %@", path.lastPathComponent]);
        return nil;
    }
    NSData *result = [NSData dataWithBytesNoCopy:data length:len freeWhenDone:YES];
    return result ?: [NSData data];
}

static BOOL BKIsRegularFile(NSString *path) {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return NO;
    return S_ISREG(st.st_mode) && !S_ISLNK(st.st_mode);
}

static NSString *BKOSVersionString(void) {
    char value[64] = {0};
    size_t size = sizeof(value) - 1;
    if (sysctlbyname("kern.osproductversion", value, &size, NULL, 0) == 0 && value[0] != '\0') {
        return [NSString stringWithUTF8String:value] ?: @"";
    }
    NSOperatingSystemVersion v = [[NSProcessInfo processInfo] operatingSystemVersion];
    return [NSString stringWithFormat:@"%ld.%ld.%ld", (long)v.majorVersion, (long)v.minorVersion, (long)v.patchVersion];
}

static NSArray<NSString *> *BKTokens(NSString *identifier, BOOL stripGroup) {
    NSString *lower = identifier.lowercaseString ?: @"";
    if (stripGroup && ([lower hasPrefix:@"group."] || [lower hasPrefix:@"grp."])) lower = [lower substringFromIndex:6];
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    NSMutableString *current = [NSMutableString string];
    for (NSUInteger i = 0; i < lower.length; i++) {
        unichar c = [lower characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) [current appendFormat:@"%C", c];
        else if (current.length) { [tokens addObject:current.copy]; current = [NSMutableString string]; }
    }
    if (current.length) [tokens addObject:current.copy];
    return tokens;
}

static NSSet<NSString *> *BKGenericTokens(void) {
    static NSSet *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        set = [NSSet setWithArray:@[
            @"com", @"org", @"net", @"io", @"me", @"co", @"dev", @"app", @"apps", @"ios",
            @"iphone", @"ipad", @"mobile", @"tweak", @"tweaks", @"bundle", @"lib", @"library",
            @"prefs", @"pref", @"preference", @"preferences", @"settings", @"setting", @"config",
            @"configuration", @"group", @"package", @"repo", @"rootless", @"roothide", @"official"
        ]];
    });
    return set;
}

static NSSet<NSString *> *BKSuffixTokens(void) {
    static NSSet *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        set = [NSSet setWithArray:@[@"prefs", @"pref", @"preferences", @"preference", @"settings", @"setting", @"config", @"configuration", @"options"]];
    });
    return set;
}

static NSString *BKCanonicalIdentifier(NSString *identifier, BOOL stripGroup) {
    NSArray<NSString *> *rawTokens = BKTokens(identifier, stripGroup);
    NSMutableArray<NSString *> *tokens = [rawTokens mutableCopy];
    while (tokens.count > 1 && [BKSuffixTokens() containsObject:tokens.lastObject]) [tokens removeLastObject];
    return [tokens componentsJoinedByString:@""] ?: @"";
}

/*
 Conservative preference-domain -> package matcher. It only links a domain to a
 package when the normalized identifiers are equal/very close, or when at least
 two non-generic tokens overlap and cover most of the smaller name. Anything
 ambiguous stays unmatched so that the UI can present it separately.
*/
static NSString *BKMatchPackage(NSString *identifier, NSArray<BKInstalledPackage *> *packages) {
    if (identifier.length == 0 || packages.count == 0) return nil;
    NSString *domainCanon = BKCanonicalIdentifier(identifier, YES);
    NSMutableArray<NSString *> *domainTokens = [NSMutableArray array];
    for (NSString *t in BKTokens(identifier, YES)) {
        if (![BKGenericTokens() containsObject:t] && ![BKSuffixTokens() containsObject:t] && t.length >= 2) [domainTokens addObject:t];
    }
    NSString *best = nil;
    NSInteger bestScore = 0;
    BOOL tied = NO;
    for (BKInstalledPackage *pkg in packages) {
        NSString *pkgCanon = BKCanonicalIdentifier(pkg.identifier, NO);
        NSInteger score = 0;
        if (domainCanon.length && [domainCanon isEqualToString:pkgCanon]) {
            score = 1000;
        } else if (domainCanon.length >= 5 && pkgCanon.length >= 5 &&
                   ([domainCanon hasPrefix:pkgCanon] || [pkgCanon hasPrefix:domainCanon]) &&
                   labs((long)domainCanon.length - (long)pkgCanon.length) <= 2) {
            score = 700;
        } else if (domainTokens.count >= 2) {
            NSMutableSet<NSString *> *pkgTokens = [NSMutableSet set];
            for (NSString *t in BKTokens(pkg.identifier, NO)) {
                if (![BKGenericTokens() containsObject:t] && t.length >= 2) [pkgTokens addObject:t];
            }
            NSMutableSet<NSString *> *domSet = [NSMutableSet setWithArray:domainTokens];
            [domSet intersectSet:pkgTokens];
            NSInteger smaller = MIN((NSInteger)domainTokens.count, (NSInteger)pkgTokens.count);
            if (domSet.count >= 2 && smaller > 0 && (NSInteger)domSet.count * 5 >= smaller * 3) score = 200 + (NSInteger)domSet.count;
        }
        if (score > bestScore) {
            bestScore = score; best = pkg.identifier; tied = NO;
        } else if (score == bestScore && score > 0) {
            tied = YES;
        }
    }
    return (bestScore >= 200 && !tied) ? best : nil;
}

static int BKCollectPackage(const bk_pkg *p, void *ctx) {
    NSMutableArray<BKInstalledPackage *> *array = (__bridge NSMutableArray<BKInstalledPackage *> *)ctx;
    BKInstalledPackage *item = [BKInstalledPackage new];
    item.identifier = BKStringFromC(p->package);
    item.version = BKStringFromC(p->version);
    item.architecture = BKStringFromC(p->architecture);
    item.role = BKStringFromC(bk_pkg_role(p, false));
    item.sourceDescription = BKStringFromC(p->source);
    item.candidate = bk_pkg_is_tweak_candidate(p, false);
    [array addObject:item];
    return 0;
}

static NSSet<NSString *> *BKReadAutoInstalled(NSString *extendedStatesPath) {
    NSMutableSet<NSString *> *autoSet = [NSMutableSet set];
    if (extendedStatesPath.length == 0) return autoSet;
    NSString *text = [NSString stringWithContentsOfFile:extendedStatesPath encoding:NSUTF8StringEncoding error:nil];
    if (!text) return autoSet;
    text = [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    for (NSString *block in [text componentsSeparatedByString:@"\n\n"]) {
        NSString *pkg = nil;
        BOOL automatic = NO;
        for (NSString *line in [block componentsSeparatedByString:@"\n"]) {
            if ([line hasPrefix:@"Package: "]) pkg = [[line substringFromIndex:9] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            else if ([line isEqualToString:@"Auto-Installed: 1"]) automatic = YES;
        }
        if (automatic && pkg.length) [autoSet addObject:pkg];
    }
    return autoSet;
}

@implementation BKBackupService

- (instancetype)initWithLayout:(BKLayout *)layout {
    self = [super init];
    if (self) _layout = layout;
    return self;
}

- (NSArray<BKInstalledPackage *> *)installedPackagesWithError:(NSError **)error {
    NSData *status = BKReadFileData(self.layout.dpkgStatusPath, 32 * 1024 * 1024, error);
    if (!status) {
#if defined(THEOS_PACKAGE_SCHEME_ROOTHIDE)
        NSString *detail = [NSString stringWithFormat:
            @"Could not read dpkg status on RootHide. Tried jbroot and rootfs candidates; selected=%@.",
            self.layout.dpkgStatusPath ?: @"unknown"];
        if (error) *error = BKMakeError(2, detail);
#endif
        return nil;
    }
    NSMutableArray<BKInstalledPackage *> *all = [NSMutableArray array];
    char *cError = NULL;
    if (bk_dpkg_parse(status.bytes, status.length, BKCollectPackage, (__bridge void *)all, &cError) != 0) {
        if (error) *error = BKTakeCError(cError, 3, @"Could not parse the dpkg status database.");
        return nil;
    }
    NSSet<NSString *> *autoSet = BKReadAutoInstalled(self.layout.extendedStatesPath);
    NSString *infoDir = self.layout.dpkgInfoDirectory;
    for (BKInstalledPackage *pkg in all) {
        pkg.manual = ![autoSet containsObject:pkg.identifier];
        NSString *listPath = [infoDir stringByAppendingPathComponent:[pkg.identifier stringByAppendingString:@".list"]];
        NSString *list = [NSString stringWithContentsOfFile:listPath encoding:NSUTF8StringEncoding error:nil];
        BOOL owns = NO;
        if (list.length) {
            for (NSString *line in [list componentsSeparatedByString:@"\n"]) {
                if ([line containsString:@"/DynamicLibraries/"] || [line containsString:@"/TweakInject/"] ||
                    [line containsString:@"/ElleKit/"] || [line containsString:@"/ellekit/"]) {
                    owns = YES;
                    break;
                }
            }
        }
        pkg.ownsInjection = owns;
        if (owns) {
            pkg.role = @"tweak";
            pkg.candidate = YES;
        } else if ([pkg.role isEqualToString:@"tweak"] || [pkg.role isEqualToString:@"theme"] ||
                   [pkg.role isEqualToString:@"widget"] || [pkg.role isEqualToString:@"font"]) {
            pkg.candidate = YES;
        }
    }
    return all;
}

- (NSArray<BKInstalledPackage *> *)candidatePackagesFrom:(NSArray<BKInstalledPackage *> *)all {
    NSMutableArray<BKInstalledPackage *> *candidates = [NSMutableArray array];
    for (BKInstalledPackage *pkg in all) {
        if (pkg.candidate || [pkg.role isEqualToString:@"tweak"] || [pkg.role isEqualToString:@"theme"] ||
            [pkg.role isEqualToString:@"widget"] || [pkg.role isEqualToString:@"font"]) {
            [candidates addObject:pkg];
        }
    }
    [candidates sortUsingComparator:^NSComparisonResult(BKInstalledPackage *a, BKInstalledPackage *b) {
        return [a.identifier compare:b.identifier];
    }];
    return candidates;
}

- (void)appendPreferencesInDirectory:(NSString *)directory
                                kind:(NSString *)kind
                             groupID:(nullable NSString *)groupID
                            packages:(NSArray<BKInstalledPackage *> *)packages
                            settings:(NSMutableDictionary<NSString *, NSDictionary *> *)settings
                            warnings:(NSMutableArray<NSString *> *)warnings {
    if (directory.length == 0) return;
    NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory error:nil];
    for (NSString *name in [names sortedArrayUsingSelector:@selector(compare:)]) {
        if ([name hasPrefix:@"."] || ![name hasSuffix:@".plist"]) continue;
        NSString *domain = [name substringToIndex:name.length - 6];
        if (!bk_valid_domain(domain.UTF8String)) continue;
        if ([domain hasPrefix:@"com.apple."] || [domain hasPrefix:@"com.backked."] ||
            [domain isEqualToString:@"NSGlobalDomain"] || [domain isEqualToString:@".GlobalPreferences"]) continue;
        NSString *path = [directory stringByAppendingPathComponent:name];
        if (!BKIsRegularFile(path)) continue;
        NSString *archivePath = groupID.length ?
            [NSString stringWithFormat:@"settings/app-groups/%@/%@.plist", groupID, domain] :
            [NSString stringWithFormat:@"settings/tweak-prefs/%@.plist", domain];
        if (settings[archivePath]) continue;

        NSData *data = nil;
        NSDictionary *plist = nil;
        NSString *matched = nil;
        if (groupID.length) {
            NSError *readError = nil;
            data = BKReadFileData(path, 4 * 1024 * 1024, &readError);
            if (!data) {
                [warnings addObject:[NSString stringWithFormat:@"Skipped %@: %@", archivePath, readError.localizedDescription ?: @"unreadable"]];
                continue;
            }
            plist = [BKPreferences dictionaryFromPlistData:data];
            if (!plist) {
                [warnings addObject:[NSString stringWithFormat:@"Skipped %@: not a valid preference plist", archivePath]];
                continue;
            }
            matched = BKMatchPackage(domain, packages);
            if (!matched) matched = BKMatchPackage(groupID, packages);
        } else {
            data = [BKPreferences effectivePlistDataForDomain:domain fallbackFile:path];
            if (!data) continue;
            plist = [BKPreferences dictionaryFromPlistData:data];
            if (!plist) continue;
            matched = BKMatchPackage(domain, packages);
        }
        BOOL sensitive = [BKPreferences containsSensitiveKeys:plist];
        NSMutableDictionary *entry = [@{
            @"domain": domain,
            @"kind": kind,
            @"archivePath": archivePath,
            @"sha256": @"",
            @"size": @(data.length),
            @"sensitive": @(sensitive),
            @"selected": @(matched != nil && !sensitive),
            @"sourcePath": path,
            @"data": data,
        } mutableCopy];
        if (groupID.length) entry[@"groupId"] = groupID;
        if (matched) entry[@"matchedPackage"] = matched;
        settings[archivePath] = entry;
    }
}

/* Internal scan; entries include the raw plist NSData under @"data". */
- (NSDictionary<NSString *, NSDictionary *> *)collectSettingsForPackages:(NSArray<BKInstalledPackage *> *)packages
                                                                  warnings:(NSMutableArray<NSString *> *)warnings {
    NSMutableDictionary<NSString *, NSDictionary *> *settings = [NSMutableDictionary dictionary];
    for (NSString *dir in self.layout.preferenceDirectories) {
        [self appendPreferencesInDirectory:dir kind:@"tweak-prefs" groupID:nil packages:packages settings:settings warnings:warnings];
    }
    for (NSDictionary<NSString *, NSString *> *container in self.layout.appGroupContainers) {
        NSString *groupId = container[@"groupId"];
        if (!groupId.length || !bk_valid_domain(groupId.UTF8String) || [groupId hasPrefix:@"com.apple."]) continue;
        [self appendPreferencesInDirectory:container[@"preferences"] kind:@"app-group" groupID:groupId packages:packages settings:settings warnings:warnings];
    }
    return settings;
}

- (NSArray<NSDictionary *> *)publicSettingEntriesFrom:(NSDictionary<NSString *, NSDictionary *> *)internal {
    NSArray<NSString *> *keys = [[internal allKeys] sortedArrayUsingSelector:@selector(compare:)];
    NSMutableArray<NSDictionary *> *result = [NSMutableArray arrayWithCapacity:keys.count];
    for (NSString *key in keys) {
        NSMutableDictionary *entry = [internal[key] mutableCopy];
        [entry removeObjectForKey:@"data"];
        [result addObject:entry];
    }
    return result;
}

- (NSArray<NSDictionary<NSString *, id> *> *)scanSourcesWithWarnings:(NSMutableArray<NSString *> *)warnings {
    NSMutableArray<NSDictionary<NSString *, id> *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSString *file in self.layout.sourceFiles) {
        NSError *readError = nil;
        NSData *data = BKReadFileData(file, 2 * 1024 * 1024, &readError);
        if (!data) {
            [warnings addObject:[NSString stringWithFormat:@"Skipped source file %@: %@", file.lastPathComponent, readError.localizedDescription ?: @"unreadable"]];
            continue;
        }
        bk_source_list list;
        memset(&list, 0, sizeof(list));
        char *cError = NULL;
        if (bk_sources_parse(data.bytes, data.length, &list, &cError) != 0) {
            [warnings addObject:[NSString stringWithFormat:@"Skipped source file %@: %@", file.lastPathComponent, cError ? [NSString stringWithUTF8String:cError] : @"invalid syntax"]];
            free(cError);
            continue;
        }
        for (size_t i = 0; i < list.len; i++) {
            char *lineC = bk_source_to_string(&list.items[i]);
            if (!lineC) continue;
            NSString *line = BKStringFromC(lineC);
            free(lineC);
            line = [line stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
            if (line.length == 0 || [seen containsObject:line]) continue;
            [seen addObject:line];
            NSMutableArray<NSString *> *components = [NSMutableArray array];
            for (size_t c = 0; c < list.items[i].component_count; c++) [components addObject:BKStringFromC(list.items[i].components[c])];
            NSMutableDictionary *entry = [@{
                @"type": BKStringFromC(list.items[i].type),
                @"uri": BKStringFromC(list.items[i].uri),
                @"suite": BKStringFromC(list.items[i].suite),
                @"components": components,
                @"text": line,
            } mutableCopy];
            if (list.items[i].options && *list.items[i].options) entry[@"options"] = BKStringFromC(list.items[i].options);
            [result addObject:entry];
        }
        bk_source_list_free(&list);
    }
    return result;
}

- (NSArray<NSDictionary *> *)publicPackageEntries:(NSArray<BKInstalledPackage *> *)packages {
    NSMutableArray *entries = [NSMutableArray arrayWithCapacity:packages.count];
    for (BKInstalledPackage *pkg in packages) {
        NSMutableDictionary *entry = [@{
            @"id": pkg.identifier,
            @"version": pkg.version,
            @"architecture": pkg.architecture ?: @"",
            @"role": pkg.role.length ? pkg.role : @"tweak",
            @"manual": @(pkg.manual),
            @"selected": @YES,
        } mutableCopy];
        if (pkg.sourceDescription.length) entry[@"source"] = pkg.sourceDescription;
        [entries addObject:entry];
    }
    return entries;
}

- (NSDictionary<NSString *, id> *)scanWithError:(NSError **)error {
    NSArray<BKInstalledPackage *> *all = [self installedPackagesWithError:error];
    if (!all) return nil;
    NSArray<BKInstalledPackage *> *candidates = [self candidatePackagesFrom:all];
    NSMutableArray<NSString *> *warnings = [NSMutableArray array];
    NSDictionary<NSString *, NSDictionary *> *internalSettings = [self collectSettingsForPackages:candidates warnings:warnings];
    NSArray<NSDictionary *> *settings = [self publicSettingEntriesFrom:internalSettings];
    NSArray<NSDictionary *> *sources = [self scanSourcesWithWarnings:warnings];
    return @{
        BKBackupPackagesKey: [self publicPackageEntries:candidates],
        BKBackupSettingsKey: settings,
        BKBackupSourcesKey: sources,
        BKBackupWarningsKey: warnings,
        @"jailbreak": self.layout.schemeName ?: @"",
    };
}

- (nullable NSData *)createArchiveWithSelection:(NSDictionary<NSString *, id> *)selection
                                       manifest:(NSDictionary<NSString *, id> **)outManifest
                                          error:(NSError **)error {
    NSArray<BKInstalledPackage *> *all = [self installedPackagesWithError:error];
    if (!all) return nil;
    NSArray<BKInstalledPackage *> *candidates = [self candidatePackagesFrom:all];
    NSMutableArray<NSString *> *warnings = [NSMutableArray array];
    NSDictionary<NSString *, NSDictionary *> *internalSettings = [self collectSettingsForPackages:candidates warnings:warnings];
    NSArray<NSDictionary *> *scannedSources = [self scanSourcesWithWarnings:warnings];

    NSSet<NSString *> *allowedPackages = [NSSet setWithArray:[candidates valueForKey:@"identifier"]];
    id requestedPackages = selection[@"packageIds"];
    NSSet<NSString *> *selectedPackageIds = nil;
    if ([requestedPackages isKindOfClass:[NSArray class]]) {
        NSMutableSet *picked = [NSMutableSet set];
        for (id item in (NSArray *)requestedPackages) {
            if ([item isKindOfClass:[NSString class]] && [allowedPackages containsObject:item]) [picked addObject:item];
        }
        selectedPackageIds = picked;
    } else {
        selectedPackageIds = allowedPackages;
    }

    NSSet<NSString *> *selectedSettingPaths = nil;
    id requestedSettings = selection[@"settingPaths"];
    if ([requestedSettings isKindOfClass:[NSArray class]]) {
        NSMutableSet *picked = [NSMutableSet set];
        for (id item in (NSArray *)requestedSettings) {
            if ([item isKindOfClass:[NSString class]] && internalSettings[item]) [picked addObject:item];
        }
        selectedSettingPaths = picked;
    } else {
        NSMutableSet *defaults = [NSMutableSet set];
        for (NSString *path in internalSettings) {
            if ([internalSettings[path][@"selected"] boolValue]) [defaults addObject:path];
        }
        selectedSettingPaths = defaults;
    }

    NSMutableArray<NSDictionary *> *manifestSettings = [NSMutableArray array];
    NSMutableArray<NSData *> *settingDatas = [NSMutableArray array];
    NSMutableArray<NSString *> *settingNames = [NSMutableArray array];
    for (NSString *path in [[internalSettings allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        if (![selectedSettingPaths containsObject:path]) continue;
        NSDictionary *entry = internalSettings[path];
        NSData *data = entry[@"data"];
        if (![data isKindOfClass:[NSData class]] || data.length == 0) {
            [warnings addObject:[NSString stringWithFormat:@"Settings %@ were empty and skipped.", path]];
            continue;
        }
        if (data.length > 4 * 1024 * 1024) {
            [warnings addObject:[NSString stringWithFormat:@"Settings %@ exceed 4 MB and were skipped.", path]];
            continue;
        }
        char hex[65];
        bk_sha256_hex(data.bytes, data.length, hex);
        NSMutableDictionary *m = [@{
            @"domain": entry[@"domain"],
            @"kind": entry[@"kind"],
            @"archivePath": entry[@"archivePath"],
            @"sha256": BKStringFromC(hex),
            @"size": @(data.length),
            @"sensitive": entry[@"sensitive"] ?: @NO,
            @"selected": @YES,
        } mutableCopy];
        if (entry[@"groupId"]) m[@"groupId"] = entry[@"groupId"];
        if (entry[@"matchedPackage"]) m[@"matchedPackage"] = entry[@"matchedPackage"];
        [manifestSettings addObject:m];
        [settingNames addObject:path];
        [settingDatas addObject:data];
    }

    NSMutableArray<NSDictionary *> *manifestPackages = [NSMutableArray array];
    NSMutableString *packagesText = [NSMutableString string];
    for (BKInstalledPackage *pkg in candidates) {
        if (![selectedPackageIds containsObject:pkg.identifier]) continue;
        NSMutableDictionary *entry = [@{
            @"id": pkg.identifier,
            @"version": pkg.version,
            @"architecture": pkg.architecture ?: @"",
            @"role": pkg.role.length ? pkg.role : @"tweak",
            @"manual": @(pkg.manual),
            @"selected": @YES,
        } mutableCopy];
        if (pkg.sourceDescription.length) entry[@"source"] = pkg.sourceDescription;
        [manifestPackages addObject:entry];
        [packagesText appendFormat:@"%@=%@\n", pkg.identifier, pkg.version];
    }

    NSMutableArray<NSDictionary *> *manifestSources = [NSMutableArray array];
    NSMutableString *sourcesText = [NSMutableString string];
    for (NSDictionary *source in scannedSources) {
        NSMutableDictionary *entry = [source mutableCopy];
        NSString *text = entry[@"text"];
        [entry removeObjectForKey:@"text"];
        [manifestSources addObject:entry];
        if (text.length) [sourcesText appendFormat:@"%@\n", text];
    }

    NSString *label = [selection[@"label"] isKindOfClass:[NSString class]] ? selection[@"label"] : @"";
    label = [label stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (label.length > 80) label = [label substringToIndex:80];
    if (label.length == 0) {
        NSDateFormatter *formatter = [NSDateFormatter new];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.dateFormat = @"yyyy-MM-dd HH:mm";
        label = [NSString stringWithFormat:@"Backup %@", [formatter stringFromDate:[NSDate date]]];
    }

    NSString *arch = @"iphoneos-arm";
#if defined(__arm64e__)
    arch = self.layout.isRootlessLike ? @"iphoneos-arm64e" : @"iphoneos-arm64";
#elif defined(__arm64__)
    arch = self.layout.isRootlessLike ? @"iphoneos-arm64" : @"iphoneos-arm";
#endif
    NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier] ?: @"com.backked";
    char *timestamp = bk_now_iso8601();
    NSString *createdAt = BKStringFromC(timestamp);
    free(timestamp);

    NSDictionary *manifest = @{
        @"format": @(BK_FORMAT_VERSION),
        @"id": [[NSUUID UUID] UUIDString],
        @"createdAt": createdAt,
        @"label": label,
        @"ios": BKOSVersionString(),
        @"layout": self.layout.schemeName ?: @"rootful",
        @"arch": arch,
        @"packageManager": bundleID,
        @"packages": manifestPackages,
        @"sources": manifestSources,
        @"settings": manifestSettings,
        @"warnings": warnings,
        @"privacy": @"plain-local",
    };
    NSError *jsonError = nil;
    NSData *manifestData = [NSJSONSerialization dataWithJSONObject:manifest options:0 error:&jsonError];
    if (!manifestData) {
        if (error) *error = jsonError ?: BKMakeError(4, @"Could not encode the backup manifest.");
        return nil;
    }

    char *cError = NULL;
    NSString *uuid = [[NSUUID UUID] UUIDString];
    NSString *tempDir = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"Backked-" stringByAppendingString:uuid]];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm createDirectoryAtPath:tempDir withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @(0700) } error:error]) return nil;
    NSString *archivePath = [tempDir stringByAppendingPathComponent:@"backup.backked"];
    size_t count = settingDatas.count;
    bk_archive_blob *blobs = count ? calloc(count, sizeof(*blobs)) : NULL;
    for (size_t i = 0; i < count; i++) {
        NSData *data = settingDatas[i];
        blobs[i].name = settingNames[i].UTF8String;
        blobs[i].data = data.bytes;
        blobs[i].len = data.length;
    }
    int rc = bk_archive_write(archivePath.fileSystemRepresentation, manifestData.bytes, packagesText.UTF8String,
                              sourcesText.UTF8String, blobs, count, &cError);
    free(blobs);
    NSData *archive = nil;
    if (rc != 0) {
        if (error) *error = BKTakeCError(cError, 4, @"Could not build the backup archive.");
    } else {
        free(cError);
        archive = [NSData dataWithContentsOfFile:archivePath options:NSDataReadingMappedIfSafe error:error];
        if (archive && archive.length > 160u * 1024u * 1024u) {
            if (error) *error = BKMakeError(5, @"Backup archive exceeds the supported size.");
            archive = nil;
        }
    }
    [fm removeItemAtPath:tempDir error:nil];
    if (archive && outManifest) *outManifest = manifest;
    return archive;
}

+ (NSString *)suggestedFileName {
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyyMMdd-HHmmss";
    return [NSString stringWithFormat:@"Backked-%@.backked", [formatter stringFromDate:[NSDate date]]];
}

@end
