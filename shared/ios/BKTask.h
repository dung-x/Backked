#import <Foundation/Foundation.h>
#import "BKLayout.h"

NS_ASSUME_NONNULL_BEGIN

@interface BKTaskResult : NSObject
@property (nonatomic, assign) BOOL launched;
@property (nonatomic, assign) int exitCode;
@property (nonatomic, strong, nullable) NSString *launchError;
@property (nonatomic, strong) NSData *outputData;
@property (nonatomic, readonly) NSString *output;
- (BOOL)succeeded;
@end

@interface BKTask : NSObject
+ (BKTaskResult *)runTool:(NSString *)path
                arguments:(NSArray<NSString *> *)arguments
               extraEnv:(nullable NSDictionary<NSString *, NSString *> *)extraEnv
                   asUID:(uid_t)uid;
+ (BKTaskResult *)runAptGet:(NSArray<NSString *> *)arguments layout:(BKLayout *)layout;
+ (BKTaskResult *)runAptCache:(NSArray<NSString *> *)arguments layout:(BKLayout *)layout;
@end

NS_ASSUME_NONNULL_END
