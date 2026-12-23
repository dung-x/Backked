#import <Foundation/Foundation.h>
#import "BKDaemonProtocol.h"

NS_ASSUME_NONNULL_BEGIN

@interface BKDaemonClient : NSObject

+ (instancetype)sharedClient;

@property (nonatomic, readonly, copy) NSString *serviceName;
@property (nonatomic, readonly, getter=isDaemonAvailable) BOOL daemonAvailable;

- (void)pingWithReply:(void (^)(NSDictionary<NSString *, id> * _Nullable info, NSString * _Nullable errorMessage))reply;
- (void)scanBackupWithReply:(void (^)(NSDictionary<NSString *, id> * _Nullable scan, NSString * _Nullable errorMessage))reply;
- (void)createBackupWithSelection:(NSDictionary<NSString *, id> *)selection
                            reply:(void (^)(NSDictionary<NSString *, id> * _Nullable item, NSString * _Nullable errorMessage))reply;
- (void)saveArchiveData:(NSData *)data
               fileName:(NSString *)fileName
                  reply:(void (^)(NSDictionary<NSString *, id> * _Nullable item, NSString * _Nullable errorMessage))reply;
- (void)listArchivesWithReply:(void (^)(NSArray<NSDictionary<NSString *, id> *> * _Nullable items, NSString * _Nullable errorMessage))reply;
- (void)loadArchiveNamed:(NSString *)fileName
                   reply:(void (^)(NSData * _Nullable data, NSString * _Nullable errorMessage))reply;
- (void)deleteArchiveNamed:(NSString *)fileName
                     reply:(void (^)(BOOL ok, NSString * _Nullable errorMessage))reply;
- (void)restoreArchiveData:(NSData *)data
                   options:(NSDictionary<NSString *, id> *)options
                     reply:(void (^)(NSDictionary<NSString *, id> * _Nullable report, NSString * _Nullable errorMessage))reply;
- (void)respringWithReply:(void (^)(BOOL ok, NSString * _Nullable errorMessage))reply;

@end

NS_ASSUME_NONNULL_END
