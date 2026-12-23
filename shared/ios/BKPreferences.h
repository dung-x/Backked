#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface BKPreferences : NSObject

+ (nullable NSData *)effectivePlistDataForDomain:(NSString *)domain
                                     fallbackFile:(nullable NSString *)filePath;

+ (BOOL)containsSensitiveKeys:(id)plistObject;
+ (BOOL)isValidPreferencePlistData:(NSData *)data;
+ (NSDictionary *)dictionaryFromPlistData:(nullable NSData *)data;

/* Atomically writes a plist, sets 0600 and (when running as root) ownership. */
+ (BOOL)writePlistData:(NSData *)data
                toPath:(NSString *)path
                   uid:(uid_t)uid
                   gid:(gid_t)gid
                 error:(NSError **)error;

/* Reloads the mobile cfprefsd cache after files are restored. */
+ (void)notifyPreferencesChangedWithKillallPath:(nullable NSString *)killallPath;

@end

NS_ASSUME_NONNULL_END
