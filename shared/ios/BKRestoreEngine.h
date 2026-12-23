#import <Foundation/Foundation.h>
#import "BKLayout.h"

NS_ASSUME_NONNULL_BEGIN

/*
 Options dictionary keys (all optional):
   @"dryRun"               NSNumber BOOL  default NO. Builds the plan without changing anything.
   @"restorePackages"      NSNumber BOOL  default YES.
   @"restoreSettings"      NSNumber BOOL  default YES.
   @"installMissingSources" NSNumber BOOL default YES.
   @"snapshot"             NSNumber BOOL  default YES. Snapshot sources and overwritten preferences.
   @"settingPaths"         NSArray<NSString *> limit settings restore to these archive paths.

 The returned report always contains @"ok" (NSNumber BOOL). On failure it also contains
 @"error" and the partially completed work is described by the remaining keys.
*/
@interface BKRestoreEngine : NSObject

- (instancetype)initWithLayout:(BKLayout *)layout;

- (NSDictionary<NSString *, id> *)restoreArchiveData:(NSData *)archiveData
                                             options:(nullable NSDictionary<NSString *, id> *)options;

@end

NS_ASSUME_NONNULL_END
