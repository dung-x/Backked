#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/* Call from the host app (Sileo/Zebra) on the main thread. Safe to call once at load. */
FOUNDATION_EXPORT void BKInstallIntoHostApplication(void);

@interface BKHostInstaller : NSObject
+ (void)install;
@end

NS_ASSUME_NONNULL_END
