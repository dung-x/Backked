#import <Foundation/Foundation.h>
#import "BKLayout.h"

NS_ASSUME_NONNULL_BEGIN

extern NSString *const BKBackupPackagesKey;
extern NSString *const BKBackupSettingsKey;
extern NSString *const BKBackupSourcesKey;
extern NSString *const BKBackupWarningsKey;

/*
 Selection keys for -createArchiveWithSelection:...:
   @"packageIds"   NSArray<NSString *>  selected package identifiers (nil = all candidates)
   @"settingPaths" NSArray<NSString *>  selected archive paths (nil = matched settings)
   @"label"        NSString             optional user label
*/
@interface BKBackupService : NSObject
@property (nonatomic, strong, readonly) BKLayout *layout;

- (instancetype)initWithLayout:(BKLayout *)layout;

/* Scans packages, sources and preference domains. Runs synchronously. */
- (nullable NSDictionary<NSString *, id> *)scanWithError:(NSError **)error;

/* Re-scans and builds a validated .backked archive in memory. */
- (nullable NSData *)createArchiveWithSelection:(nullable NSDictionary<NSString *, id> *)selection
                                     manifest:(NSDictionary<NSString *, id> * _Nullable * _Nullable)outManifest
                                        error:(NSError **)error;

+ (NSString *)suggestedFileName;

@end

NS_ASSUME_NONNULL_END
