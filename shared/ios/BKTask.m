#import "BKTask.h"

#import <errno.h>
#import <fcntl.h>
#import <spawn.h>
#import <stdlib.h>
#import <string.h>
#import <sys/wait.h>
#import <unistd.h>

extern char **environ;

@implementation BKTaskResult
- (NSString *)output {
    if (self.outputData.length == 0) return @"";
    NSString *s = [[NSString alloc] initWithData:self.outputData encoding:NSUTF8StringEncoding];
    if (s) return s;
    return [[NSString alloc] initWithData:self.outputData encoding:NSISOLatin1StringEncoding] ?: @"";
}
- (BOOL)succeeded { return self.launched && self.exitCode == 0; }
@end

@implementation BKTask

+ (BKTaskResult *)runTool:(NSString *)path
                arguments:(NSArray<NSString *> *)arguments
                 extraEnv:(NSDictionary<NSString *, NSString *> *)extraEnv
                    asUID:(uid_t)uid {
    BKTaskResult *result = [BKTaskResult new];
    result.exitCode = -1;
    result.outputData = [NSData data];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (path.length == 0 || ![fm isExecutableFileAtPath:path]) {
        result.launchError = [NSString stringWithFormat:@"Executable not found: %@", path];
        return result;
    }

    int pipefd[2];
    if (pipe(pipefd) != 0) {
        result.launchError = [NSString stringWithFormat:@"pipe failed: %s", strerror(errno)];
        return result;
    }

    NSMutableArray<NSString *> *argvStrings = [NSMutableArray arrayWithObject:path];
    [argvStrings addObjectsFromArray:arguments ?: @[]];
    char **argv = calloc(argvStrings.count + 1, sizeof(char *));
    if (!argv) {
        close(pipefd[0]); close(pipefd[1]);
        result.launchError = @"Out of memory";
        return result;
    }
    for (NSUInteger i = 0; i < argvStrings.count; i++) argv[i] = strdup(argvStrings[i].UTF8String);

    NSMutableDictionary<NSString *, NSString *> *env = [[[NSProcessInfo processInfo] environment] mutableCopy];
    NSString *toolDir = [path stringByDeletingLastPathComponent];
    NSString *existingPath = env[@"PATH"] ?: @"/usr/bin:/bin:/usr/sbin:/sbin";
    env[@"PATH"] = [NSString stringWithFormat:@"%@:%@", toolDir, existingPath];
    if (extraEnv) [env addEntriesFromDictionary:extraEnv];
    char **envp = calloc(env.count + 1, sizeof(char *));
    __block NSUInteger ei = 0;
    [env enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
        NSString *entry = [NSString stringWithFormat:@"%@=%@", key, value];
        envp[ei++] = strdup(entry.UTF8String);
    }];

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_adddup2(&actions, pipefd[1], STDOUT_FILENO);
    posix_spawn_file_actions_adddup2(&actions, pipefd[1], STDERR_FILENO);
    posix_spawn_file_actions_addclose(&actions, pipefd[0]);
    posix_spawn_file_actions_addclose(&actions, pipefd[1]);
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);

    /* All Backked tools are fixed system/bootstrap executables. The helper
       already runs as root; avoid private posix_spawnattr_setuid_np APIs that
       are not declared by the public iOS SDK. */
    (void)uid;
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);

    pid_t pid = 0;
    int rc = posix_spawn(&pid, path.fileSystemRepresentation, &actions, &attr, argv, envp);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attr);
    close(pipefd[1]);
    for (NSUInteger i = 0; argv[i]; i++) free(argv[i]);
    free(argv);
    for (NSUInteger i = 0; envp[i]; i++) free(envp[i]);
    free(envp);
    if (rc != 0) {
        close(pipefd[0]);
        result.launchError = [NSString stringWithFormat:@"Could not launch %@: %s", path, strerror(rc)];
        return result;
    }
    result.launched = YES;

    NSMutableData *output = [NSMutableData data];
    char buffer[8192];
    for (;;) {
        ssize_t n = read(pipefd[0], buffer, sizeof(buffer));
        if (n > 0) [output appendBytes:buffer length:(NSUInteger)n];
        else if (n == 0) break;
        else if (errno == EINTR) continue;
        else break;
    }
    close(pipefd[0]);
    result.outputData = output;

    int status = 0;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) break;
    }
    if (WIFEXITED(status)) result.exitCode = WEXITSTATUS(status);
    else if (WIFSIGNALED(status)) result.exitCode = 128 + WTERMSIG(status);
    else result.exitCode = -1;
    return result;
}

+ (NSDictionary<NSString *, NSString *> *)aptEnvironmentForLayout:(BKLayout *)layout {
    return @{
        @"DEBIAN_FRONTEND": @"noninteractive",
        @"APT::Get::Assume-Yes": @"true",
        @"PATH": [layout bootstrapSearchPath],
    };
}

+ (BKTaskResult *)runAptGet:(NSArray<NSString *> *)arguments layout:(BKLayout *)layout {
    NSMutableArray<NSString *> *base = [NSMutableArray arrayWithObjects:
        @"-o", @"APT::Sandbox::User=root",
        @"-o", @"DPkg::Lock::Timeout=30",
        @"-o", @"Dpkg::Options::=--force-confdef",
        @"-o", @"Dpkg::Options::=--force-confold",
        @"-y",
        nil];
    [base addObjectsFromArray:arguments];
    return [self runTool:layout.aptGetPath arguments:base extraEnv:[self aptEnvironmentForLayout:layout] asUID:0];
}

+ (BKTaskResult *)runAptCache:(NSArray<NSString *> *)arguments layout:(BKLayout *)layout {
    return [self runTool:layout.aptCachePath arguments:arguments extraEnv:[self aptEnvironmentForLayout:layout] asUID:0];
}

@end
