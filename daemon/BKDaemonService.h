#import <Foundation/Foundation.h>
#import "BKDaemonProtocol.h"

NS_ASSUME_NONNULL_BEGIN

@interface BKDaemonService : NSObject <BKDaemonProtocol>

+ (instancetype)sharedService;

@end

NS_ASSUME_NONNULL_END
