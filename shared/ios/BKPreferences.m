#import "BKPreferences.h"
#import "BKLayout.h"
#import "BKTask.h"

#import <errno.h>
#import <fcntl.h>
#import <string.h>
#import <sys/stat.h>
#import <unistd.h>

@interface BKPreferences ()
+ (nullable NSData *)serializedPlist:(NSDictionary *)dict;
+ (BOOL)isValidPlistObject:(id)obj;
@end

@implementation BKPreferences

+ (NSData *)effectivePlistDataForDomain:(NSString *)domain fallbackFile:(NSString *)filePath {
    /* The helper daemon runs as root; CFPreferences would read root's domains,
       not mobile's. Always read mobile's preference files directly from disk. */
    if (geteuid() != 0) {
        NSDictionary *effective = nil;
        CFPropertyListRef values = CFPreferencesCopyMultiple(NULL, (__bridge CFStringRef)domain,
                                                             kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        if (values) {
            if (CFPropertyListIsValid(values, kCFPropertyListXMLFormat_v1_0) || CFPropertyListIsValid(values, kCFPropertyListBinaryFormat_v1_0)) {
                id obj = CFBridgingRelease(values);
                if ([obj isKindOfClass:[NSDictionary class]]) effective = obj;
            } else {
                CFRelease(values);
            }
        }
        if (effective.count > 0) return [self serializedPlist:effective];
    }
    if (filePath.length == 0) return nil;
    NSData *disk = [NSData dataWithContentsOfFile:filePath options:NSDataReadingMappedIfSafe error:nil];
    if (!disk || disk.length == 0 || disk.length > 4u * 1024u * 1024u) return nil;
    NSDictionary *fromDisk = [self dictionaryFromPlistData:disk];
    if (!fromDisk) return nil;
    return [self serializedPlist:fromDisk];
}

+ (nullable NSData *)serializedPlist:(NSDictionary *)dict {
    if (![self isValidPlistObject:dict]) return nil;
    NSError *error = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:dict
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0
                                                               error:&error];
    if (!data || data.length > 4 * 1024 * 1024) return nil;
    return data;
}

+ (BOOL)isValidPlistObject:(id)obj {
    return [NSPropertyListSerialization propertyList:obj isValidForFormat:NSPropertyListBinaryFormat_v1_0];
}

+ (NSDictionary *)dictionaryFromPlistData:(NSData *)data {
    if (data.length == 0) return nil;
    NSError *error = nil;
    id plist = [NSPropertyListSerialization propertyListWithData:data
                                                         options:NSPropertyListImmutable
                                                          format:NULL
                                                           error:&error];
    return [plist isKindOfClass:[NSDictionary class]] ? plist : nil;
}

+ (BOOL)isValidPreferencePlistData:(NSData *)data {
    if (data.length == 0 || data.length > 4 * 1024 * 1024) return NO;
    return [self dictionaryFromPlistData:data] != nil;
}

+ (BOOL)containsSensitiveKeys:(id)plistObject {
    static NSSet<NSString *> *needles;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        needles = [NSSet setWithArray:@[
            @"password", @"passcode", @"passwd", @"token", @"secret", @"license",
            @"email", @"apikey", @"api_key", @"credential", @"authkey", @"auth_key",
            @"serialnumber", @"serial_number", @"account", @"username"
        ]];
    });
    NSMutableArray *stack = [NSMutableArray arrayWithObject:plistObject ?: @{}];
    NSUInteger visited = 0;
    while (stack.count > 0 && visited++ < 10000) {
        id obj = stack.lastObject;
        [stack removeLastObject];
        if ([obj isKindOfClass:[NSDictionary class]]) {
            for (id key in (NSDictionary *)obj) {
                if ([key isKindOfClass:[NSString class]]) {
                    NSString *lower = [(NSString *)key lowercaseString];
                    for (NSString *needle in needles) {
                        if ([lower containsString:needle]) return YES;
                    }
                }
                id value = ((NSDictionary *)obj)[key];
                if ([value isKindOfClass:[NSDictionary class]] || [value isKindOfClass:[NSArray class]]) [stack addObject:value];
            }
        } else if ([obj isKindOfClass:[NSArray class]]) {
            for (id value in (NSArray *)obj) {
                if ([value isKindOfClass:[NSDictionary class]] || [value isKindOfClass:[NSArray class]]) [stack addObject:value];
            }
        }
    }
    return NO;
}

+ (BOOL)writePlistData:(NSData *)data
                toPath:(NSString *)path
                   uid:(uid_t)uid
                   gid:(gid_t)gid
                 error:(NSError **)error {
    if (![self isValidPreferencePlistData:data]) {
        if (error) *error = [NSError errorWithDomain:BKBackkedErrorDomain code:20 userInfo:@{ NSLocalizedDescriptionKey: @"Refusing to write an invalid preference plist." }];
        return NO;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [path stringByDeletingLastPathComponent];
    if (![fm fileExistsAtPath:dir]) {
        if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @(0755) } error:error]) return NO;
    }
    NSString *temp = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@".%@.tmp-%@", path.lastPathComponent, [[NSUUID UUID] UUIDString]]];
    int fd = open(temp.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, 0600);
    if (fd < 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Could not create a temporary preference file: %s", strerror(errno)] }];
        return NO;
    }
    const uint8_t *bytes = data.bytes;
    size_t remaining = data.length;
    BOOL ok = YES;
    int savedErrno = 0;
    while (remaining > 0) {
        ssize_t written = write(fd, bytes, remaining);
        if (written < 0) {
            if (errno == EINTR) continue;
            savedErrno = errno;
            ok = NO;
            break;
        }
        bytes += written;
        remaining -= (size_t)written;
    }
    if (ok && fchmod(fd, 0600) != 0) { savedErrno = errno; ok = NO; }
    if (ok && geteuid() == 0 && fchown(fd, uid, gid) != 0) { savedErrno = errno; ok = NO; }
    if (ok && fsync(fd) != 0) { savedErrno = errno; ok = NO; }
    close(fd);
    if (ok && rename(temp.fileSystemRepresentation, path.fileSystemRepresentation) != 0) { savedErrno = errno; ok = NO; }
    if (!ok) {
        unlink(temp.fileSystemRepresentation);
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:savedErrno userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Could not write preference %@: %s", path.lastPathComponent, strerror(savedErrno)] }];
        return NO;
    }
    return YES;
}

+ (void)notifyPreferencesChangedWithKillallPath:(NSString *)killallPath {
    BOOL sent = NO;
    if (killallPath.length && [[NSFileManager defaultManager] isExecutableFileAtPath:killallPath]) {
        BKTaskResult *r = [BKTask runTool:killallPath arguments:@[@"-HUP", @"cfprefsd"] extraEnv:nil asUID:501];
        sent = r.launched && r.exitCode == 0;
    }
    if (!sent) {
        BKTaskResult *r = [BKTask runTool:@"/usr/bin/killall" arguments:@[@"-HUP", @"cfprefsd"] extraEnv:nil asUID:0];
        (void)r;
    }
}

@end
