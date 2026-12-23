#ifndef BK_DAEMON_PROTOCOL_H
#define BK_DAEMON_PROTOCOL_H

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#define BK_DAEMON_SERVICE_NAME "com.backked.daemon"

@protocol BKDaemonProtocol <NSObject>
- (void)pingWithReply:(void (^)(NSDictionary<NSString *, id> *info))reply;
- (void)scanBackupWithReply:(void (^)(NSDictionary<NSString *, id> * _Nullable scan, NSString * _Nullable errorMessage))reply;
- (void)createBackupWithSelection:(NSDictionary<NSString *, id> *)selection
                            reply:(void (^)(NSDictionary<NSString *, id> * _Nullable item, NSString * _Nullable errorMessage))reply;
- (void)saveArchiveData:(NSData *)data
               fileName:(NSString *)fileName
                  reply:(void (^)(NSDictionary<NSString *, id> * _Nullable item, NSString * _Nullable errorMessage))reply;
- (void)listArchivesWithReply:(void (^)(NSArray<NSDictionary<NSString *, id> *> *items, NSString * _Nullable errorMessage))reply;
- (void)loadArchiveNamed:(NSString *)fileName
                   reply:(void (^)(NSData * _Nullable data, NSString * _Nullable errorMessage))reply;
- (void)deleteArchiveNamed:(NSString *)fileName
                     reply:(void (^)(BOOL ok, NSString * _Nullable errorMessage))reply;
- (void)restoreArchiveData:(NSData *)data
                   options:(NSDictionary<NSString *, id> *)options
                     reply:(void (^)(NSDictionary<NSString *, id> *report))reply;
- (void)respringWithReply:(void (^)(BOOL ok, NSString * _Nullable errorMessage))reply;
@end

NS_ASSUME_NONNULL_END

#endif
