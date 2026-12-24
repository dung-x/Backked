#import "BKLayout.h"

#import <sys/stat.h>
#import <unistd.h>

#ifndef BK_SCHEME_ROOTFUL
#define BK_SCHEME_ROOTFUL 0
#endif
#ifndef BK_SCHEME_ROOTLESS
#define BK_SCHEME_ROOTLESS 0
#endif
#ifndef BK_SCHEME_ROOTHIDE
#define BK_SCHEME_ROOTHIDE 0
#endif

#if BK_SCHEME_ROOTHIDE || defined(THEOS_PACKAGE_SCHEME_ROOTHIDE)
#import <roothide.h>
#endif

NSString *const BKBackkedErrorDomain = @"com.backked.error";

@implementation BKLayout

+ (instancetype)currentLayout {
    static BKLayout *layout;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ layout = [[self alloc] init]; });
    return layout;
}

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
#if BK_SCHEME_ROOTHIDE || defined(THEOS_PACKAGE_SCHEME_ROOTHIDE)
    _scheme = BKJailbreakSchemeRootHide;
    _schemeName = @"roothide";
#elif BK_SCHEME_ROOTLESS || defined(THEOS_PACKAGE_SCHEME_ROOTLESS)
    _scheme = BKJailbreakSchemeRootless;
    _schemeName = @"rootless";
#else
    _scheme = BKJailbreakSchemeRootful;
    _schemeName = @"rootful";
#endif
    _jbRoot = [self resolveJbRoot];
    return self;
}

- (NSString *)resolveJbRoot {
#if BK_SCHEME_ROOTHIDE || defined(THEOS_PACKAGE_SCHEME_ROOTHIDE)
    NSString *root = jbroot(@"/");
#elif BK_SCHEME_ROOTLESS || defined(THEOS_PACKAGE_SCHEME_ROOTLESS)
    NSString *root = @"/var/jb";
#else
    NSString *root = @"/";
#endif
    if (![root isKindOfClass:[NSString class]] || root.length == 0) root = @"/";
    while (root.length > 1 && [root hasSuffix:@"/"]) root = [root substringToIndex:root.length - 1];
    return root;
}

- (BOOL)isRootlessLike {
    return self.scheme != BKJailbreakSchemeRootful;
}

- (NSString *)jbPath:(NSString *)logicalPath {
    if (![logicalPath isKindOfClass:[NSString class]] || logicalPath.length == 0) return self.jbRoot;
    if (![logicalPath hasPrefix:@"/"]) logicalPath = [@"/" stringByAppendingString:logicalPath];
#if BK_SCHEME_ROOTHIDE || defined(THEOS_PACKAGE_SCHEME_ROOTHIDE)
    NSString *resolved = jbroot(logicalPath);
    return [resolved isKindOfClass:[NSString class]] && resolved.length ? resolved : [self.jbRoot stringByAppendingString:logicalPath];
#elif BK_SCHEME_ROOTLESS || defined(THEOS_PACKAGE_SCHEME_ROOTLESS)
    return [@"/var/jb" stringByAppendingString:logicalPath];
#else
    return logicalPath;
#endif
}

- (NSString *)persistentStorePath {
    return @"/var/mobile/Library/Application Support/Backked";
}

- (NSString *)backupsDirectory {
    return [self.persistentStorePath stringByAppendingPathComponent:@"Backups"];
}

- (NSString *)restoreSnapshotsDirectory {
    return [self.persistentStorePath stringByAppendingPathComponent:@"RestoreSnapshots"];
}

- (NSString *)stagingDirectory {
    return [self.persistentStorePath stringByAppendingPathComponent:@"Staging"];
}

- (NSString *)dpkgStatusPath {
#if BK_SCHEME_ROOTHIDE || defined(THEOS_PACKAGE_SCHEME_ROOTHIDE)
    /* RootHide exposes the package database at the real rootfs path in most
       Bootstrap builds. Probe the logical jbroot path first for compatibility,
       then fall back to rootfs, /private/var, and /var so the scan is layout-safe. */
    NSArray<NSString *> *candidates = @[
        [self jbPath:@"/var/lib/dpkg/status"],
        jbroot(@"/var/lib/dpkg/status"),
        @"/var/lib/dpkg/status",
        @"/private/var/lib/dpkg/status",
    ];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in candidates) {
        if ([fm isReadableFileAtPath:path]) return path;
    }
#endif
    return [self jbPath:@"/var/lib/dpkg/status"];
}

- (NSString *)dpkgInfoDirectory {
#if BK_SCHEME_ROOTHIDE || defined(THEOS_PACKAGE_SCHEME_ROOTHIDE)
    NSArray<NSString *> *candidates = @[
        [self jbPath:@"/var/lib/dpkg/info"],
        jbroot(@"/var/lib/dpkg/info"),
        @"/var/lib/dpkg/info",
        @"/private/var/lib/dpkg/info",
    ];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in candidates) {
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:path isDirectory:&isDir] && isDir) return path;
    }
#endif
    return [self jbPath:@"/var/lib/dpkg/info"];
}

- (NSString *)extendedStatesPath {
    NSString *path = [self jbPath:@"/var/lib/apt/extended_states"];
    return [[NSFileManager defaultManager] fileExistsAtPath:path] ? path : nil;
}

- (NSString *)sourcesDirectory {
#if BK_SCHEME_ROOTHIDE || defined(THEOS_PACKAGE_SCHEME_ROOTHIDE)
    NSArray<NSString *> *candidates = @[
        [self jbPath:@"/etc/apt/sources.list.d"],
        jbroot(@"/etc/apt/sources.list.d"),
        @"/etc/apt/sources.list.d",
        @"/private/etc/apt/sources.list.d",
    ];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in candidates) {
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:path isDirectory:&isDir] && isDir) return path;
    }
#endif
    return [self jbPath:@"/etc/apt/sources.list.d"];
}

- (NSString *)mainSourcesFile {
#if BK_SCHEME_ROOTHIDE || defined(THEOS_PACKAGE_SCHEME_ROOTHIDE)
    NSArray<NSString *> *candidates = @[
        [self jbPath:@"/etc/apt/sources.list"],
        jbroot(@"/etc/apt/sources.list"),
        @"/etc/apt/sources.list",
        @"/private/etc/apt/sources.list",
    ];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in candidates) {
        if ([fm isReadableFileAtPath:path]) return path;
    }
#endif
    NSString *path = [self jbPath:@"/etc/apt/sources.list"];
    return [[NSFileManager defaultManager] fileExistsAtPath:path] ? path : nil;
}

- (NSArray<NSString *> *)sourceFiles {
    NSMutableArray<NSString *> *files = [NSMutableArray array];
    NSString *main = self.mainSourcesFile;
    if (main) [files addObject:main];
    NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:self.sourcesDirectory error:nil];
    for (NSString *name in [names sortedArrayUsingSelector:@selector(compare:)]) {
        if ([name hasPrefix:@"."]) continue;
        if (![name hasSuffix:@".list"] && ![name hasSuffix:@".sources"]) continue;
        [files addObject:[self.sourcesDirectory stringByAppendingPathComponent:name]];
    }
    return files;
}

- (NSArray<NSString *> *)preferenceDirectories {
    NSMutableArray<NSString *> *dirs = [NSMutableArray array];
#if BK_SCHEME_ROOTHIDE || defined(THEOS_PACKAGE_SCHEME_ROOTHIDE)
    NSArray<NSString *> *candidates = @[
        [self jbPath:@"/var/mobile/Library/Preferences"],
        jbroot(@"/var/mobile/Library/Preferences"),
        @"/var/mobile/Library/Preferences",
        @"/private/var/mobile/Library/Preferences",
    ];
#else
    NSArray<NSString *> *candidates = @[
        [self jbPath:@"/var/mobile/Library/Preferences"],
        @"/var/mobile/Library/Preferences",
    ];
#endif
    for (NSString *dir in candidates) {
        if (![dirs containsObject:dir]) [dirs addObject:dir];
    }
    return dirs;
}

- (NSString *)tweakPreferencesTargetDirectory {
    /* Rootless and RootHide redirect tweak preferences into the bootstrap root. */
    return [self jbPath:@"/var/mobile/Library/Preferences"];
}

- (NSString *)appGroupsBaseDirectory {
#if BK_SCHEME_ROOTHIDE || defined(THEOS_PACKAGE_SCHEME_ROOTHIDE)
    NSArray<NSString *> *candidates = @[
        [self jbPath:@"/var/mobile/Containers/Shared/AppGroup"],
        jbroot(@"/var/mobile/Containers/Shared/AppGroup"),
        @"/var/mobile/Containers/Shared/AppGroup",
        @"/private/var/mobile/Containers/Shared/AppGroup",
    ];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in candidates) {
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:path isDirectory:&isDir] && isDir) return path;
    }
#endif
    return [self jbPath:@"/var/mobile/Containers/Shared/AppGroup"];
}

- (NSArray<NSDictionary<NSString *, NSString *> *> *)appGroupContainers {
    NSMutableArray<NSDictionary<NSString *, NSString *> *> *results = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSMutableArray<NSString *> *bases = [NSMutableArray array];
    NSString *jbBase = self.appGroupsBaseDirectory;
    if (jbBase) [bases addObject:jbBase];
    if (![bases containsObject:@"/var/mobile/Containers/Shared/AppGroup"]) {
        [bases addObject:@"/var/mobile/Containers/Shared/AppGroup"];
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *base in bases) {
        NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:base error:nil];
        for (NSString *entry in entries) {
            if ([entry hasPrefix:@"."]) continue;
            NSString *container = [base stringByAppendingPathComponent:entry];
            NSString *metadataPath = [container stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"];
            NSDictionary *metadata = [NSDictionary dictionaryWithContentsOfFile:metadataPath];
            NSString *groupID = metadata[@"MCMMetadataIdentifier"];
            if (![groupID isKindOfClass:[NSString class]] || groupID.length == 0) continue;
            if ([groupID hasPrefix:@"com.apple."] || groupID.length > 200) continue;
            if ([seen containsObject:groupID]) continue;
            NSString *prefs = [container stringByAppendingPathComponent:@"Library/Preferences"];
            BOOL isDir = NO;
            if (![fm fileExistsAtPath:prefs isDirectory:&isDir] || !isDir) continue;
            [seen addObject:groupID];
            [results addObject:@{ @"groupId": groupID, @"container": container, @"preferences": prefs }];
        }
    }
    return results;
}

- (NSString *)preferencePathForAppGroup:(NSString *)groupID
                                  domain:(NSString *)domain
                                   error:(NSError **)error {
    if (groupID.length == 0 || [groupID hasPrefix:@"com.apple."] || domain.length == 0 || [domain hasPrefix:@"com.apple."]) {
        if (error) *error = [NSError errorWithDomain:BKBackkedErrorDomain code:10 userInfo:@{ NSLocalizedDescriptionKey: @"Invalid App Group preference target." }];
        return nil;
    }
    for (NSDictionary<NSString *, NSString *> *container in [self appGroupContainers]) {
        if ([container[@"groupId"] isEqualToString:groupID]) {
            return [container[@"preferences"] stringByAppendingPathComponent:[domain stringByAppendingString:@".plist"]];
        }
    }
    if (error) *error = [NSError errorWithDomain:BKBackkedErrorDomain code:11 userInfo:@{
        NSLocalizedDescriptionKey: [NSString stringWithFormat:@"App Group container %@ is not present on this device.", groupID]
    }];
    return nil;
}

- (NSString *)bootstrapToolPath:(NSString *)name {
    return [self jbPath:[@"/usr/bin/" stringByAppendingString:name]];
}

- (NSString *)aptGetPath { return [self bootstrapToolPath:@"apt-get"]; }
- (NSString *)aptCachePath { return [self bootstrapToolPath:@"apt-cache"]; }
- (NSString *)killallPath { return [self bootstrapToolPath:@"killall"]; }

- (NSString *)bootstrapSearchPath {
    if (self.scheme == BKJailbreakSchemeRootless) {
        return @"/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin";
    }
    return @"/usr/bin:/usr/sbin:/bin:/sbin";
}

@end
