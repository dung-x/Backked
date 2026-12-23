#import "BKDaemonClient.h"
#import <objc/message.h>

#define BK_STR2(x) #x
#define BK_STR(x) BK_STR2(x)

@interface BKDaemonClient ()
@property (nonatomic, strong, nullable) NSXPCConnection *connection;
@end

@implementation BKDaemonClient

+ (instancetype)sharedClient {
    static BKDaemonClient *client;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ client = [[self alloc] init]; });
    return client;
}

- (instancetype)init {
    self = [super init];
    if (self) _serviceName = @BK_STR(BK_DAEMON_SERVICE_NAME);
    return self;
}

- (NSXPCConnection *)activeConnection {
    @synchronized (self) {
        if (!self.connection) {
            /* -initWithMachServiceName:options: exists in Foundation on iOS
               (used by system daemons) but is marked unavailable in the public
               SDK headers, so dispatch it dynamically. */
            NSXPCConnection *c = ((id (*)(id, SEL, NSString *, NSUInteger))objc_msgSend)(
                [NSXPCConnection alloc], @selector(initWithMachServiceName:options:), self.serviceName, NSXPCConnectionPrivileged);
            c.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(BKDaemonProtocol)];
            __weak typeof(self) weakSelf = self;
            c.invalidationHandler = ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                @synchronized (strongSelf) { strongSelf.connection = nil; }
            };
            c.interruptionHandler = ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                @synchronized (strongSelf) { strongSelf.connection = nil; }
            };
            [c resume];
            self.connection = c;
        }
        return self.connection;
    }
}

- (id<BKDaemonProtocol>)proxyWithErrorHandler:(void (^)(NSString *message))handler {
    NSXPCConnection *connection = [self activeConnection];
    return [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
        NSString *message = error.localizedDescription ?: @"Backked helper is unavailable.";
        handler(message);
    }];
}

- (void)pingWithReply:(void (^)(NSDictionary<NSString *, id> *, NSString *))reply {
    [[self proxyWithErrorHandler:^(NSString *message) { reply(nil, message); }] pingWithReply:^(NSDictionary<NSString *, id> *info) {
        reply(info, nil);
    }];
}

- (void)scanBackupWithReply:(void (^)(NSDictionary<NSString *, id> *, NSString *))reply {
    [[self proxyWithErrorHandler:^(NSString *message) { reply(nil, message); }] scanBackupWithReply:^(NSDictionary<NSString *, id> *scan, NSString *errorMessage) {
        reply(scan, errorMessage);
    }];
}

- (void)createBackupWithSelection:(NSDictionary<NSString *, id> *)selection reply:(void (^)(NSDictionary<NSString *, id> *, NSString *))reply {
    [[self proxyWithErrorHandler:^(NSString *message) { reply(nil, message); }] createBackupWithSelection:selection reply:^(NSDictionary<NSString *, id> *item, NSString *errorMessage) {
        reply(item, errorMessage);
    }];
}

- (void)saveArchiveData:(NSData *)data fileName:(NSString *)fileName reply:(void (^)(NSDictionary<NSString *, id> *, NSString *))reply {
    [[self proxyWithErrorHandler:^(NSString *message) { reply(nil, message); }] saveArchiveData:data fileName:fileName reply:^(NSDictionary<NSString *, id> *item, NSString *errorMessage) {
        reply(item, errorMessage);
    }];
}

- (void)listArchivesWithReply:(void (^)(NSArray<NSDictionary<NSString *, id> *> *, NSString *))reply {
    [[self proxyWithErrorHandler:^(NSString *message) { reply(nil, message); }] listArchivesWithReply:^(NSArray<NSDictionary<NSString *, id> *> *items, NSString *errorMessage) {
        reply(items, errorMessage);
    }];
}

- (void)loadArchiveNamed:(NSString *)fileName reply:(void (^)(NSData *, NSString *))reply {
    [[self proxyWithErrorHandler:^(NSString *message) { reply(nil, message); }] loadArchiveNamed:fileName reply:^(NSData *data, NSString *errorMessage) {
        reply(data, errorMessage);
    }];
}

- (void)deleteArchiveNamed:(NSString *)fileName reply:(void (^)(BOOL, NSString *))reply {
    [[self proxyWithErrorHandler:^(NSString *message) { reply(NO, message); }] deleteArchiveNamed:fileName reply:^(BOOL ok, NSString *errorMessage) {
        reply(ok, errorMessage);
    }];
}

- (void)restoreArchiveData:(NSData *)data options:(NSDictionary<NSString *, id> *)options reply:(void (^)(NSDictionary<NSString *, id> *, NSString *))reply {
    [[self proxyWithErrorHandler:^(NSString *message) { reply(nil, message); }] restoreArchiveData:data options:options reply:^(NSDictionary<NSString *, id> *report) {
        if ([report[@"ok"] boolValue]) reply(report, nil);
        else reply(report, report[@"error"] ?: @"Restore failed.");
    }];
}

- (void)respringWithReply:(void (^)(BOOL, NSString *))reply {
    [[self proxyWithErrorHandler:^(NSString *message) { reply(NO, message); }] respringWithReply:^(BOOL ok, NSString *errorMessage) {
        reply(ok, errorMessage);
    }];
}

- (BOOL)isDaemonAvailable {
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block BOOL available = NO;
    [self pingWithReply:^(NSDictionary<NSString *, id> *info, NSString *errorMessage) {
        available = (info != nil && errorMessage == nil);
        dispatch_semaphore_signal(sem);
    }];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)));
    return available;
}

@end
