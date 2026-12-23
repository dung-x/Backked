#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, BKJailbreakScheme) {
    BKJailbreakSchemeRootful = 0,
    BKJailbreakSchemeRootless = 1,
    BKJailbreakSchemeRootHide = 2,
};

extern NSString *const BKBackkedErrorDomain;

@interface BKLayout : NSObject

@property (nonatomic, readonly) BKJailbreakScheme scheme;
@property (nonatomic, readonly, copy) NSString *schemeName;
@property (nonatomic, readonly, copy) NSString *jbRoot;

+ (instancetype)currentLayout;

/* Resolves a bootstrap-relative path such as @"/usr/bin/apt-get". */
- (NSString *)jbPath:(NSString *)logicalPath;

/* Real rootfs paths that survive re-jailbreaking. */
- (NSString *)persistentStorePath;
- (NSString *)backupsDirectory;
- (NSString *)restoreSnapshotsDirectory;
- (NSString *)stagingDirectory;

/* Package database and sources. */
- (NSString *)dpkgStatusPath;
- (NSString *)dpkgInfoDirectory;
- (nullable NSString *)extendedStatesPath;
- (NSString *)sourcesDirectory;
- (nullable NSString *)mainSourcesFile;
- (NSArray<NSString *> *)sourceFiles;

/* Preference discovery. Primary JB prefs first, then real rootfs prefs. */
- (NSArray<NSString *> *)preferenceDirectories;
- (NSString *)tweakPreferencesTargetDirectory;
- (NSString *)appGroupsBaseDirectory;
- (NSArray<NSDictionary<NSString *, NSString *> *> *)appGroupContainers;
- (nullable NSString *)preferencePathForAppGroup:(NSString *)groupID
                                           domain:(NSString *)domain
                                            error:(NSError **)error;

/* Bootstrap tools. The returned path is a real executable path. */
- (NSString *)bootstrapToolPath:(NSString *)name;
- (NSString *)aptGetPath;
- (NSString *)aptCachePath;
- (NSString *)killallPath;

/* PATH value for bootstrap tools. RootHide and rootful use logical paths. */
- (NSString *)bootstrapSearchPath;

- (BOOL)isRootlessLike;

@end

NS_ASSUME_NONNULL_END
