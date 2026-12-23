#import "BKDaemonService.h"
#import "BKLayout.h"
#import "BKRestoreEngine.h"
#import "BKBackupService.h"
#import "BKTask.h"

#import "bk_archive.h"
#import "bk_util.h"

#import <sys/stat.h>
#import <unistd.h>

#ifndef BK_VERSION
#define BK_VERSION "0.1.0"
#endif

#define BK_STR2(x) #x
#define BK_STR(x) BK_STR2(x)

static NSString *const BKDaemonErrorDomain = @"com.backked.daemon";

static NSString *BKDStringFromC(const char *value) {
    if (!value) return @"";
    NSString *str = [NSString stringWithUTF8String:value];
    return str ?: @"";
}

static BOOL BKDIsSafeArchiveFileName(NSString *name) {
    if (![name isKindOfClass:[NSString class]]) return NO;
    if (name.length < 9 || name.length > 128) return NO;
    if (![name hasSuffix:@".backked"]) return NO;
    if ([name hasPrefix:@"."] || [name containsString:@"/"] || [name containsString:@":"]) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"];
    return [name rangeOfCharacterFromSet:[allowed invertedSet]].location == NSNotFound;
}

static NSString *BKDISO8601FromDate(NSDate *date) {
    static NSISO8601DateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [[NSISO8601DateFormatter alloc] init];
        formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime;
    });
    return date ? [formatter stringFromDate:date] : @"";
}

static NSDictionary *BKDSummaryFromOpenArchive(bk_archive *archive) {
    NSMutableDictionary *summary = [NSMutableDictionary dictionary];
    summary[@"id"] = BKDStringFromC(bk_archive_string(archive, "id"));
    summary[@"label"] = BKDStringFromC(bk_archive_string(archive, "label"));
    summary[@"createdAt"] = BKDStringFromC(bk_archive_string(archive, "createdAt"));
    summary[@"ios"] = BKDStringFromC(bk_archive_string(archive, "ios"));
    summary[@"layout"] = BKDStringFromC(bk_archive_string(archive, "layout"));
    summary[@"arch"] = BKDStringFromC(bk_archive_string(archive, "arch"));
    summary[@"packageManager"] = BKDStringFromC(bk_archive_string(archive, "packageManager"));
    summary[@"packageCount"] = @(bk_archive_package_count(archive));
    summary[@"settingCount"] = @(bk_archive_setting_count(archive));
    NSUInteger sensitive = 0;
    for (size_t i = 0; i < bk_archive_setting_count(archive); i++) {
        const bk_archive_setting *setting = bk_archive_setting_at(archive, i);
        if (setting && setting->sensitive) sensitive++;
    }
    summary[@"sensitiveCount"] = @(sensitive);
    NSUInteger warningCount = 0;
    const char *manifestJSON = bk_archive_manifest_json(archive);
    if (manifestJSON) {
        NSData *data = [NSData dataWithBytes:manifestJSON length:strlen(manifestJSON)];
        id manifest = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([manifest isKindOfClass:[NSDictionary class]]) {
            id warnings = ((NSDictionary *)manifest)[@"warnings"];
            if ([warnings isKindOfClass:[NSArray class]]) warningCount = [warnings count];
        }
    }
    summary[@"warningsCount"] = @(warningCount);
    return summary;
}

static BOOL BKDIsRegularFile(NSString *path, off_t *sizeOut) {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return NO;
    if (!S_ISREG(st.st_mode) || S_ISLNK(st.st_mode)) return NO;
    if (sizeOut) *sizeOut = st.st_size;
    return YES;
}

@interface BKDaemonService ()
@property (nonatomic, strong) BKLayout *layout;
@property (nonatomic, strong) BKRestoreEngine *restoreEngine;
- (BOOL)ensureDirectory:(NSString *)directory mode:(mode_t)mode errorMessage:(NSString **)errorMessage;
- (NSDictionary *)validateArchiveData:(NSData *)data errorMessage:(NSString **)errorMessage;
- (NSString *)pathForArchiveNamed:(NSString *)fileName;
- (NSDictionary *)saveArchiveData:(NSData *)data fileName:(NSString *)fileName errorMessage:(NSString **)errorMessage;
@end

@implementation BKDaemonService

+ (instancetype)sharedService {
    static BKDaemonService *service;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        service = [[self alloc] init];
    });
    return service;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _layout = [BKLayout currentLayout];
        _restoreEngine = [[BKRestoreEngine alloc] initWithLayout:_layout];
    }
    return self;
}

- (BOOL)ensureDirectory:(NSString *)directory mode:(mode_t)mode errorMessage:(NSString **)errorMessage {
    NSError *error = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @(mode) } error:&error]) {
        if (errorMessage) *errorMessage = error.localizedDescription ?: @"Could not create a directory.";
        return NO;
    }
    return YES;
}

- (nullable NSDictionary *)validateArchiveData:(NSData *)data errorMessage:(NSString **)errorMessage {
    if (![data isKindOfClass:[NSData class]] || data.length == 0) {
        if (errorMessage) *errorMessage = @"The archive is empty.";
        return nil;
    }
    if (data.length > 160u * 1024u * 1024u) {
        if (errorMessage) *errorMessage = @"The archive exceeds the supported size.";
        return nil;
    }
    NSString *staging = self.layout.stagingDirectory;
    NSString *createError = nil;
    if (![self ensureDirectory:staging mode:0700 errorMessage:&createError]) {
        if (errorMessage) *errorMessage = createError;
        return nil;
    }
    NSString *tempPath = [staging stringByAppendingPathComponent:[[[NSUUID UUID] UUIDString] stringByAppendingString:@".backked"]];
    NSError *writeError = nil;
    if (![data writeToFile:tempPath options:NSDataWritingAtomic error:&writeError]) {
        if (errorMessage) *errorMessage = writeError.localizedDescription ?: @"Could not stage the archive.";
        return nil;
    }
    chmod(tempPath.fileSystemRepresentation, 0600);
    char *cError = NULL;
    bk_archive *archive = bk_archive_open(tempPath.fileSystemRepresentation, &cError);
    [[NSFileManager defaultManager] removeItemAtPath:tempPath error:nil];
    if (!archive) {
        if (errorMessage) *errorMessage = cError ? [NSString stringWithUTF8String:cError] : @"Invalid archive.";
        free(cError);
        return nil;
    }
    NSDictionary *summary = BKDSummaryFromOpenArchive(archive);
    bk_archive_free(archive);
    return summary;
}

- (nullable NSString *)pathForArchiveNamed:(NSString *)fileName {
    if (!BKDIsSafeArchiveFileName(fileName)) return nil;
    NSString *directory = self.layout.backupsDirectory;
    NSString *path = [directory stringByAppendingPathComponent:fileName];
    if (![[path stringByStandardizingPath] hasPrefix:[[directory stringByStandardizingPath] stringByAppendingString:@"/"]]) return nil;
    return path;
}

- (void)pingWithReply:(void (^)(NSDictionary<NSString *, id> *))reply {
    reply(@{
        @"service": @BK_STR(BK_DAEMON_SERVICE_NAME),
        @"version": @BK_STR(BK_VERSION),
        @"layout": self.layout.schemeName ?: @"rootful",
        @"pid": @(getpid()),
        @"uid": @(geteuid()),
    });
}

- (nullable NSDictionary *)saveArchiveData:(NSData *)data fileName:(NSString *)fileName errorMessage:(NSString **)errorMessage {
    if (![data isKindOfClass:[NSData class]] || data.length == 0) {
        if (errorMessage) *errorMessage = @"The backup archive is empty.";
        return nil;
    }
    if (![fileName isKindOfClass:[NSString class]] || !BKDIsSafeArchiveFileName(fileName)) {
        if (errorMessage) *errorMessage = @"The backup file name is invalid. Use letters, numbers, dashes and dots ending in .backked.";
        return nil;
    }
    NSString *validationError = nil;
    NSDictionary *summary = [self validateArchiveData:data errorMessage:&validationError];
    if (!summary) {
        if (errorMessage) *errorMessage = [NSString stringWithFormat:@"The backup failed validation: %@", validationError ?: @"unknown error"];
        return nil;
    }
    NSString *backupsDir = self.layout.backupsDirectory;
    NSString *dirError = nil;
    if (![self ensureDirectory:backupsDir mode:0700 errorMessage:&dirError]) {
        if (errorMessage) *errorMessage = dirError ?: @"Could not create the backups directory.";
        return nil;
    }
    NSString *base = [fileName substringToIndex:fileName.length - @".backked".length];
    NSString *candidate = fileName;
    NSString *finalPath = nil;
    for (NSUInteger attempt = 1; attempt <= 200; attempt++) {
        NSString *testPath = [backupsDir stringByAppendingPathComponent:candidate];
        struct stat st;
        if (lstat(testPath.fileSystemRepresentation, &st) != 0) {
            finalPath = testPath;
            break;
        }
        candidate = [NSString stringWithFormat:@"%@-%lu.backked", base, (unsigned long)(attempt + 1)];
    }
    if (!finalPath) {
        if (errorMessage) *errorMessage = @"Could not choose a unique backup file name.";
        return nil;
    }
    NSError *writeError = nil;
    if (![data writeToFile:finalPath options:NSDataWritingAtomic error:&writeError]) {
        if (errorMessage) *errorMessage = writeError.localizedDescription ?: @"Could not write the backup archive.";
        return nil;
    }
    chmod(finalPath.fileSystemRepresentation, 0600);
    NSMutableDictionary *item = [summary mutableCopy];
    item[@"fileName"] = candidate;
    item[@"size"] = @(data.length);
    item[@"modifiedAt"] = BKDISO8601FromDate([NSDate date]);
    item[@"valid"] = @YES;
    return item;
}

- (void)saveArchiveData:(NSData *)data
               fileName:(NSString *)fileName
                  reply:(void (^)(NSDictionary<NSString *, id> * _Nullable, NSString * _Nullable))reply {
    @synchronized (self) {
        @try {
            NSString *message = nil;
            NSDictionary *item = [self saveArchiveData:data fileName:fileName errorMessage:&message];
            reply(item, item ? nil : message);
        } @catch (NSException *exception) {
            reply(nil, exception.reason ?: @"Unexpected error while saving the backup.");
        }
    }
}

- (void)scanBackupWithReply:(void (^)(NSDictionary<NSString *, id> * _Nullable, NSString * _Nullable))reply {
    @synchronized (self) {
        @try {
            NSError *error = nil;
            BKBackupService *service = [[BKBackupService alloc] initWithLayout:self.layout];
            NSDictionary *scan = [service scanWithError:&error];
            if (!scan) {
                reply(nil, error.localizedDescription ?: @"Could not scan this device.");
                return;
            }
            reply(scan, nil);
        } @catch (NSException *exception) {
            reply(nil, exception.reason ?: @"Unexpected error while scanning.");
        }
    }
}

- (void)createBackupWithSelection:(NSDictionary<NSString *, id> *)selection
                            reply:(void (^)(NSDictionary<NSString *, id> * _Nullable, NSString * _Nullable))reply {
    @synchronized (self) {
        @try {
            selection = [selection isKindOfClass:[NSDictionary class]] ? selection : @{};
            NSError *error = nil;
            BKBackupService *service = [[BKBackupService alloc] initWithLayout:self.layout];
            NSData *archive = [service createArchiveWithSelection:selection manifest:NULL error:&error];
            if (!archive) {
                reply(nil, error.localizedDescription ?: @"Could not create the backup archive.");
                return;
            }
            NSString *message = nil;
            NSString *fileName = [BKBackupService suggestedFileName];
            NSDictionary *item = [self saveArchiveData:archive fileName:fileName errorMessage:&message];
            reply(item, item ? nil : message);
        } @catch (NSException *exception) {
            reply(nil, exception.reason ?: @"Unexpected error while creating the backup.");
        }
    }
}

- (void)listArchivesWithReply:(void (^)(NSArray<NSDictionary<NSString *, id> *> *, NSString * _Nullable))reply {
    @synchronized (self) {
        @try {
            NSString *backupsDir = self.layout.backupsDirectory;
            NSFileManager *fm = [NSFileManager defaultManager];
            if (![fm fileExistsAtPath:backupsDir]) {
                reply(@[], nil);
                return;
            }
            NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:backupsDir error:nil];
            NSMutableArray<NSDictionary *> *items = [NSMutableArray array];
            for (NSString *name in names) {
                if (!BKDIsSafeArchiveFileName(name)) continue;
                NSString *path = [backupsDir stringByAppendingPathComponent:name];
                off_t size = 0;
                if (!BKDIsRegularFile(path, &size)) continue;
                NSDictionary *attributes = [fm attributesOfItemAtPath:path error:nil];
                NSDate *modified = attributes[NSFileModificationDate] ?: [NSDate distantPast];
                NSMutableDictionary *item = [@{
                    @"fileName": name,
                    @"size": @(size),
                    @"modifiedAt": BKDISO8601FromDate(modified),
                    @"valid": @NO,
                } mutableCopy];
                if (size <= 0 || size > 160LL * 1024 * 1024) {
                    item[@"error"] = @"Archive is empty or too large.";
                } else {
                    char *cError = NULL;
                    bk_archive *archive = bk_archive_open(path.fileSystemRepresentation, &cError);
                    if (archive) {
                        [item addEntriesFromDictionary:BKDSummaryFromOpenArchive(archive)];
                        item[@"valid"] = @YES;
                        bk_archive_free(archive);
                    } else {
                        item[@"error"] = cError ? [NSString stringWithUTF8String:cError] : @"Invalid archive.";
                    }
                    free(cError);
                }
                [items addObject:item];
            }
            [items sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                NSComparisonResult byDate = [b[@"modifiedAt"] compare:a[@"modifiedAt"]];
                if (byDate != NSOrderedSame) return byDate;
                return [a[@"fileName"] compare:b[@"fileName"]];
            }];
            reply(items, nil);
        } @catch (NSException *exception) {
            reply(nil, exception.reason ?: @"Unexpected error while listing backups.");
        }
    }
}

- (void)loadArchiveNamed:(NSString *)fileName
                   reply:(void (^)(NSData * _Nullable, NSString * _Nullable))reply {
    @synchronized (self) {
        @try {
            NSString *path = [self pathForArchiveNamed:fileName];
            if (!path) {
                reply(nil, @"Invalid backup file name.");
                return;
            }
            off_t size = 0;
            if (!BKDIsRegularFile(path, &size)) {
                reply(nil, @"Backup not found.");
                return;
            }
            if (size <= 0 || size > 160LL * 1024 * 1024) {
                reply(nil, @"Backup is empty or too large.");
                return;
            }
            NSError *error = nil;
            NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:&error];
            if (!data) {
                reply(nil, error.localizedDescription ?: @"Could not read the backup archive.");
                return;
            }
            reply(data, nil);
        } @catch (NSException *exception) {
            reply(nil, exception.reason ?: @"Unexpected error while loading the backup.");
        }
    }
}

- (void)deleteArchiveNamed:(NSString *)fileName
                     reply:(void (^)(BOOL, NSString * _Nullable))reply {
    @synchronized (self) {
        @try {
            NSString *path = [self pathForArchiveNamed:fileName];
            if (!path) {
                reply(NO, @"Invalid backup file name.");
                return;
            }
            off_t size = 0;
            if (!BKDIsRegularFile(path, &size)) {
                reply(NO, @"Backup not found.");
                return;
            }
            NSError *error = nil;
            if (![[NSFileManager defaultManager] removeItemAtPath:path error:&error]) {
                reply(NO, error.localizedDescription ?: @"Could not delete the backup.");
                return;
            }
            reply(YES, nil);
        } @catch (NSException *exception) {
            reply(NO, exception.reason ?: @"Unexpected error while deleting the backup.");
        }
    }
}

- (void)restoreArchiveData:(NSData *)data
                   options:(NSDictionary<NSString *, id> *)options
                     reply:(void (^)(NSDictionary<NSString *, id> *))reply {
    @synchronized (self) {
        @try {
            NSDictionary *report = [self.restoreEngine restoreArchiveData:data options:options];
            reply(report ?: @{ @"ok": @NO, @"error": @"The restore engine returned no result." });
        } @catch (NSException *exception) {
            reply(@{ @"ok": @NO, @"error": exception.reason ?: @"Unexpected error during restore." });
        }
    }
}

- (void)respringWithReply:(void (^)(BOOL, NSString * _Nullable))reply {
    @synchronized (self) {
        @try {
            NSString *killall = self.layout.killallPath;
            BKTaskResult *result = [BKTask runTool:killall arguments:@[@"-9", @"SpringBoard"] extraEnv:nil asUID:0];
            if (!result.launched) {
                result = [BKTask runTool:@"/usr/bin/killall" arguments:@[@"-9", @"SpringBoard"] extraEnv:nil asUID:0];
            }
            if (!result.launched) {
                reply(NO, result.launchError ?: @"Could not run killall.");
                return;
            }
            if (result.exitCode != 0 && result.exitCode != 1) {
                NSString *output = [result.output stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                reply(NO, output.length ? output : [NSString stringWithFormat:@"killall exited with status %d.", result.exitCode]);
                return;
            }
            reply(YES, nil);
        } @catch (NSException *exception) {
            reply(NO, exception.reason ?: @"Unexpected error while respringing.");
        }
    }
}

@end
