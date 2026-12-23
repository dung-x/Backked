#import <Foundation/Foundation.h>
#import "BKDaemonProtocol.h"
#import "BKDaemonService.h"
#import "BKLayout.h"

#import <objc/message.h>
#import <signal.h>
#import <stdint.h>
#import <sys/param.h>
#import <sys/stat.h>
#import <unistd.h>

#ifndef BK_VERSION
#define BK_VERSION "0.1.0"
#endif

/* libproc.h is a private SDK header; declare the one symbol we use. */
extern int proc_pidpath(pid_t pid, void *buffer, uint32_t buffersize);
#ifndef PROC_PIDPATHINFO_MAXSIZE
#define PROC_PIDPATHINFO_MAXSIZE (4 * MAXPATHLEN)
#endif

#define BK_STR2(x) #x
#define BK_STR(x) BK_STR2(x)

@interface BKDaemonListener : NSObject <NSXPCListenerDelegate>
@end

@implementation BKDaemonListener

- (BOOL)isAllowedClient:(NSXPCConnection *)connection {
#ifdef BK_DEBUG_ALLOW_ALL_CLIENTS
    return YES;
#else
    pid_t pid = connection.processIdentifier;
    if (pid <= 0 || pid == getpid()) return NO;
    char pathBuffer[PROC_PIDPATHINFO_MAXSIZE] = {0};
    int length = proc_pidpath(pid, pathBuffer, sizeof(pathBuffer) - 1);
    if (length <= 0) return NO;
    NSString *path = [NSString stringWithUTF8String:pathBuffer];
    if (!path.length) return NO;
    if ([path containsString:@"/Sileo.app/"] || [path containsString:@"/Zebra.app/"]) return YES;
    if ([path.lastPathComponent isEqualToString:@"backked-cli"]) return YES;
    return NO;
#endif
}

- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection {
    if (![self isAllowedClient:connection]) {
        pid_t pid = connection.processIdentifier;
        char pathBuffer[PROC_PIDPATHINFO_MAXSIZE] = {0};
        proc_pidpath(pid, pathBuffer, sizeof(pathBuffer) - 1);
        NSLog(@"[Backked] rejected XPC connection from pid %d (%s)", pid, pathBuffer);
        return NO;
    }
    connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(BKDaemonProtocol)];
    connection.exportedObject = [BKDaemonService sharedService];
    connection.interruptionHandler = ^{
        // Connection went away; nothing global to clean up.
    };
    connection.invalidationHandler = ^{
        // Connection invalidated.
    };
    [connection resume];
    return YES;
}

@end

int main(int argc, char **argv) {
    @autoreleasepool {
        if (geteuid() != 0) {
            fprintf(stderr, "backkedd must run as root (euid=%d)\n", (int)geteuid());
            return 1;
        }
        umask(077);
        signal(SIGPIPE, SIG_IGN);
        [[NSFileManager defaultManager] changeCurrentDirectoryPath:@"/"];

        BKDaemonListener *delegate = [[BKDaemonListener alloc] init];
        NSXPCListener *listener = ((id (*)(id, SEL, NSString *))objc_msgSend)(
            [NSXPCListener alloc], @selector(initWithMachServiceName:), @BK_STR(BK_DAEMON_SERVICE_NAME));
        if (!listener) {
            fprintf(stderr, "backkedd could not create XPC listener\n");
            return 1;
        }
        listener.delegate = delegate;
        [listener resume];
        NSLog(@"[Backked] backkedd %s listening on %@ (%@)", BK_VERSION, @BK_STR(BK_DAEMON_SERVICE_NAME), [BKLayout currentLayout].schemeName);
        [[NSRunLoop mainRunLoop] run];
    }
    return 0;
}
