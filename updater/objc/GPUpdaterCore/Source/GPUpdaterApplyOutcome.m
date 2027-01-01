#import "GPUpdaterApplyOutcome.h"
#import "GPUpdaterPrivateFile.h"
#if defined(_WIN32)
#include <windows.h>
#else
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/file.h>
#include <unistd.h>
#if defined(__APPLE__)
#include <sys/sysctl.h>
#endif
#endif

static NSString * const GPApplyOutcomeRequestFileName = @"apply-request.json";
static NSString * const GPApplyOutcomeStateFileName = @"update-state.json";
static NSString * const GPApplyOutcomePlanFileName = @"update-plan.json";
static NSString * const GPApplyOutcomeLockFileName = @"update.lock";
static NSString * const GPApplyOutcomeScriptFileName = @"apply-appimage.sh";

// How long after the app quits to install an update the helper may take to
// start on it. Longer than the two minutes the helper waits for the quit.
static const NSTimeInterval GPApplyOutcomeStartGrace = 150.0;

static NSString *GPApplyOutcomeStringValue(id value) {
  return [value isKindOfClass:[NSString class]] ? value : nil;
}

static NSDictionary *GPApplyOutcomeDictionaryValue(id value) {
  return [value isKindOfClass:[NSDictionary class]] ? value : nil;
}

static NSDictionary *GPApplyOutcomeLoadJSON(NSString *path) {
  NSData *data = [NSData dataWithContentsOfFile:path];
  if (data == nil) {
    return nil;
  }
  id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
  return GPApplyOutcomeDictionaryValue(object);
}

// When a process started, in the system's own units, so that a process ID
// used again by another process is noticed. nil when it can't be read.
static NSString *GPApplyOutcomeStartOfProcess(int pid) {
#if defined(_WIN32)
  NSString *start = nil;
  HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, (DWORD)pid);
  if (process != NULL) {
    FILETIME created, exited, kernel, user;
    if (GetProcessTimes(process, &created, &exited, &kernel, &user)) {
      start = [NSString stringWithFormat:@"%lu.%lu", (unsigned long)created.dwHighDateTime, (unsigned long)created.dwLowDateTime];
    }
    CloseHandle(process);
  }
  return start;
#elif defined(__APPLE__)
  struct kinfo_proc info;
  size_t size = sizeof(info);
  int name[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, pid };
  if (sysctl(name, 4, &info, &size, NULL, 0) != 0 || size == 0) {
    return nil;
  }
  return [NSString stringWithFormat:@"%ld.%ld", (long)info.kp_proc.p_starttime.tv_sec, (long)info.kp_proc.p_starttime.tv_usec];
#elif defined(__linux__)
  // The 22nd field. The second is the program's name in parentheses, which
  // can hold spaces and parentheses itself, so count from the last ")".
  char path[64];
  char text[1024];
  snprintf(path, sizeof(path), "/proc/%d/stat", pid);
  FILE *file = fopen(path, "r");
  if (file == NULL) {
    return nil;
  }
  size_t length = fread(text, 1, sizeof(text) - 1, file);
  fclose(file);
  text[length] = '\0';
  char *field = strrchr(text, ')');
  int index;
  for (index = 2; field != NULL && index < 22; index++) {
    field = strchr(field + 1, ' ');
  }
  unsigned long long start = 0;
  if (field == NULL || sscanf(field, " %llu", &start) != 1) {
    return nil;
  }
  return [NSString stringWithFormat:@"%llu", start];
#else
  (void)pid;
  return nil;
#endif
}

static BOOL GPApplyOutcomeProcessIsRunning(int pid) {
#if defined(_WIN32)
  HANDLE process = OpenProcess(SYNCHRONIZE, FALSE, (DWORD)pid);
  if (process == NULL) {
    return NO;
  }
  BOOL running = WaitForSingleObject(process, 0) == WAIT_TIMEOUT;
  CloseHandle(process);
  return running;
#else
  return kill((pid_t)pid, 0) == 0 || errno == EPERM;
#endif
}

// Whether the app asked for an install so recently that the helper may not
// have started on it yet.
static BOOL GPApplyOutcomeRequestIsRecent(NSString *directory) {
  NSString *path = [directory stringByAppendingPathComponent:GPApplyOutcomeRequestFileName];
  NSDate *requested = [[[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL] fileModificationDate];
  return requested != nil && fabs([requested timeIntervalSinceNow]) < GPApplyOutcomeStartGrace;
}

typedef enum {
  GPApplyOutcomeLockTaken,
  // Another process kept it for two seconds.
  GPApplyOutcomeLockBusy,
  // The attempt failed, and another process may hold the lock or get it.
  GPApplyOutcomeLockFailed,
  // This file system has no locks, for any process.
  GPApplyOutcomeLockUnsupported
} GPApplyOutcomeLockResult;

// Held while one process looks at the directory and clears it, or writes a
// plan there, so that a plan can't arrive between the look and the clearing.
// The system drops it if the process dies. The file stays: removing it would
// let two processes lock different files.
static GPApplyOutcomeLockResult GPApplyOutcomeLock(NSString *directory, intptr_t *lock) {
  *lock = 0;
  NSString *path = [directory stringByAppendingPathComponent:GPApplyOutcomeLockFileName];
  int attempt;
  for (attempt = 0; attempt < 40; attempt++) {
    if (attempt > 0) {
      [NSThread sleepForTimeInterval:0.05];
    }
#if defined(_WIN32)
    HANDLE file = CreateFileW((const wchar_t *)[path cStringUsingEncoding:NSUnicodeStringEncoding],
                              GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (file != INVALID_HANDLE_VALUE) {
      *lock = (intptr_t)file;
      return GPApplyOutcomeLockTaken;
    }
    if (GetLastError() != ERROR_SHARING_VIOLATION) {
      return GPApplyOutcomeLockFailed;
    }
#else
    int file = open([path fileSystemRepresentation], O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (file < 0) {
      if (errno == EINTR) {
        continue;
      }
      return GPApplyOutcomeLockFailed;
    }
    if (flock(file, LOCK_EX | LOCK_NB) == 0) {
      *lock = (intptr_t)file + 1;
      return GPApplyOutcomeLockTaken;
    }
    int lockError = errno;
    close(file);
    if (lockError == ENOTSUP || lockError == EOPNOTSUPP || lockError == ENOSYS) {
      return GPApplyOutcomeLockUnsupported;
    }
    if (lockError != EWOULDBLOCK && lockError != EINTR) {
      return GPApplyOutcomeLockFailed;
    }
#endif
  }
  return GPApplyOutcomeLockBusy;
}

static void GPApplyOutcomeUnlock(intptr_t lock) {
  if (lock == 0) {
    return;
  }
#if defined(_WIN32)
  CloseHandle((HANDLE)lock);
#else
  close((int)(lock - 1));
#endif
}

NSString *GPUpdaterDescribeMSIExitCode(NSInteger code) {
  switch (code) {
    case 1260:
      return @"Windows blocked the installer: a software restriction policy on this computer does not allow it";
    case 1601:
      return @"the Windows Installer service could not be reached";
    case 1602:
      return @"the installation was cancelled";
    case 1603:
      return @"Windows Installer hit a fatal error during the installation";
    case 1618:
      return @"another installation was already in progress";
    case 1619:
    case 1620:
      return @"Windows Installer could not open the downloaded installer";
    case 1622:
      return @"Windows Installer could not write its log file";
    case 1625:
      return @"Windows Installer is turned off on this computer by policy (an administrator may have to install it)";
    case 1633:
      return @"the installer does not support this version of Windows or this processor";
    case 1638:
      return @"another version of the app is already installed";
    case 1639:
      return @"Windows Installer rejected the command line it was given";
    case 1730:
      return @"an administrator has to install it";
    default:
      return [NSString stringWithFormat:@"Windows Installer reported error %ld", (long)code];
  }
}

@interface GPUpdaterApplyOutcome ()
@property (nonatomic, readwrite, copy) NSString *status;
@property (nonatomic, readwrite, copy) NSString *version;
@property (nonatomic, readwrite, copy) NSString *backend;
@property (nonatomic, readwrite, copy) NSString *failureReason;
@property (nonatomic, readwrite) NSInteger installerExitCode;
@property (nonatomic, readwrite, retain) NSURL *downloadURL;
@property (nonatomic, readwrite, copy) NSString *logPath;
@end

@implementation GPUpdaterApplyOutcome

@synthesize status = _status;
@synthesize version = _version;
@synthesize backend = _backend;
@synthesize failureReason = _failureReason;
@synthesize installerExitCode = _installerExitCode;
@synthesize downloadURL = _downloadURL;
@synthesize logPath = _logPath;

- (BOOL)failed {
  return [[self status] isEqualToString:@"failed"];
}

- (BOOL)refusedByPolicy {
  return [self failed] && ([self installerExitCode] == 1625 || [self installerExitCode] == 1260);
}

+ (BOOL)recordRequestInDirectory:(NSString *)directory
                         version:(NSString *)version
                         backend:(NSString *)backend
                     downloadURL:(NSURL *)downloadURL {
  if ([directory length] == 0) {
    return NO;
  }

  NSMutableDictionary *request = [NSMutableDictionary dictionary];
  [request setObject:[NSNumber numberWithInt:1] forKey:@"formatVersion"];
  if ([version length] > 0) {
    [request setObject:version forKey:@"version"];
  }
  if ([backend length] > 0) {
    [request setObject:backend forKey:@"backend"];
  }
  if ([[downloadURL absoluteString] length] > 0) {
    [request setObject:[downloadURL absoluteString] forKey:@"downloadUrl"];
  }

  NSData *data = [NSJSONSerialization dataWithJSONObject:request options:NSJSONWritingPrettyPrinted error:NULL];
  if (data == nil) {
    return NO;
  }
  [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
  return [data writeToFile:[directory stringByAppendingPathComponent:GPApplyOutcomeRequestFileName] atomically:YES];
}

static NSError *GPApplyOutcomeError(NSInteger code, NSString *message) {
  return [NSError errorWithDomain:@"GPUpdaterApplyOutcomeErrorDomain" code:code
                         userInfo:[NSDictionary dictionaryWithObject:message forKey:NSLocalizedDescriptionKey]];
}

+ (BOOL)isOwnerRecordForCurrentProcess:(id)record {
  NSDictionary *owner = GPApplyOutcomeDictionaryValue(record);
  return owner != nil && [owner isEqual:[self ownerRecordForCurrentProcess]];
}

+ (BOOL)claimInstallInDirectory:(NSString *)directory
                        version:(NSString *)version
                        backend:(NSString *)backend
                    downloadURL:(NSURL *)downloadURL
                         script:(NSString **)script
                          error:(NSError **)error {
  NSError *problem = nil;
  NSString *scriptPath = nil;
  intptr_t lock = 0;
  GPApplyOutcomeLockResult result = [directory length] > 0 ? GPApplyOutcomeLock(directory, &lock) : GPApplyOutcomeLockBusy;
  if (result != GPApplyOutcomeLockTaken && result != GPApplyOutcomeLockUnsupported) {
    problem = GPApplyOutcomeError(2, @"The folder for updates could not be locked. Wait a moment, then try again.");
  } else {
    // Both have to be this process's: another window's helper can still
    // finish, and replace the state, after this one has written its plan.
    NSDictionary *plan = GPApplyOutcomeLoadJSON([directory stringByAppendingPathComponent:GPApplyOutcomePlanFileName]);
    NSDictionary *state = GPApplyOutcomeLoadJSON([directory stringByAppendingPathComponent:GPApplyOutcomeStateFileName]);
    NSDictionary *execution = GPApplyOutcomeDictionaryValue([plan objectForKey:@"execution"]);
    NSDictionary *apply = GPApplyOutcomeDictionaryValue([state objectForKey:@"apply"]);
    scriptPath = GPApplyOutcomeStringValue([apply objectForKey:@"script"]);
    // A missing file is nobody's: that update is gone.
    BOOL otherPlan = plan != nil && ![self isOwnerRecordForCurrentProcess:[execution objectForKey:@"owner"]];
    BOOL otherState = state != nil && ![self isOwnerRecordForCurrentProcess:[apply objectForKey:@"owner"]];
    if (otherPlan || otherState) {
      problem = GPApplyOutcomeError(3, @"Another window has started an update since this one was prepared. Check for updates again.");
    } else if (plan == nil || ![GPApplyOutcomeStringValue([state objectForKey:@"status"]) isEqualToString:@"readyToApply"] ||
               ([backend isEqualToString:@"appimage"] &&
                ([scriptPath length] == 0 || ![[NSFileManager defaultManager] fileExistsAtPath:scriptPath]))) {
      problem = GPApplyOutcomeError(4, @"The prepared update is no longer there. Check for updates again.");
    } else if (![self recordRequestInDirectory:directory version:version backend:backend downloadURL:downloadURL]) {
      problem = GPApplyOutcomeError(5, @"The update could not be started: its folder can't be written to.");
    }
  }
  GPApplyOutcomeUnlock(lock);
  if (script != NULL) {
    *script = problem == nil ? scriptPath : nil;
  }
  if (error != NULL) {
    *error = problem;
  }
  return problem == nil;
}

+ (void)removeRequestInDirectory:(NSString *)directory {
  if ([directory length] > 0) {
    [[NSFileManager defaultManager] removeItemAtPath:[directory stringByAppendingPathComponent:GPApplyOutcomeRequestFileName] error:NULL];
  }
}

+ (instancetype)outcomeInDirectory:(NSString *)directory {
  if ([directory length] == 0) {
    return nil;
  }

  NSDictionary *request = GPApplyOutcomeLoadJSON([directory stringByAppendingPathComponent:GPApplyOutcomeRequestFileName]);
  if (request == nil) {
    return nil;
  }

  NSDictionary *state = GPApplyOutcomeLoadJSON([directory stringByAppendingPathComponent:GPApplyOutcomeStateFileName]);
  NSString *status = GPApplyOutcomeStringValue([state objectForKey:@"status"]);
  // Still being applied: the installer may be running now.
  if ([status isEqualToString:@"applying"]) {
    return nil;
  }
  if ([status length] == 0) {
    status = @"unknown";
  }

  GPUpdaterApplyOutcome *outcome = [[[self alloc] init] autorelease];
  [outcome setStatus:status];
  [outcome setVersion:GPApplyOutcomeStringValue([request objectForKey:@"version"])];
  [outcome setBackend:GPApplyOutcomeStringValue([request objectForKey:@"backend"])];
  NSString *downloadURLString = GPApplyOutcomeStringValue([request objectForKey:@"downloadUrl"]);
  if ([downloadURLString length] > 0) {
    [outcome setDownloadURL:[NSURL URLWithString:downloadURLString]];
  }

  if (![outcome failed]) {
    return outcome;
  }

  NSDictionary *errorDictionary = GPApplyOutcomeDictionaryValue([state objectForKey:@"error"]);
  id exitCode = [errorDictionary objectForKey:@"exitCode"];
  NSString *reason = nil;
  if ([exitCode isKindOfClass:[NSNumber class]] && [exitCode integerValue] != 0) {
    [outcome setInstallerExitCode:[exitCode integerValue]];
    reason = GPUpdaterDescribeMSIExitCode([exitCode integerValue]);
  } else {
    // The helper's own words: its message, then the error's details.
    NSString *message = GPApplyOutcomeStringValue([state objectForKey:@"message"]);
    NSString *detail = GPApplyOutcomeStringValue([errorDictionary objectForKey:@"message"]);
    if ([message length] > 0 && [detail length] > 0) {
      reason = [NSString stringWithFormat:@"%@ (%@)", message, detail];
    } else if ([message length] > 0) {
      reason = message;
    } else if ([detail length] > 0) {
      reason = detail;
    } else {
      reason = @"the update helper reported a failure";
    }
  }
  [outcome setFailureReason:reason];

  NSEnumerator *enumerator = [[NSArray arrayWithObjects:@"msiexec.log", @"apply-appimage.log", nil] objectEnumerator];
  NSString *logName = nil;
  while ((logName = [enumerator nextObject]) != nil) {
    NSString *logPath = [directory stringByAppendingPathComponent:logName];
    if ([[NSFileManager defaultManager] fileExistsAtPath:logPath]) {
      [outcome setLogPath:logPath];
      break;
    }
  }

  return outcome;
}

- (void)removeFinishedDownloadsInDirectory:(NSString *)directory {
  if ([directory length] == 0 || !([self failed] || [[self status] isEqualToString:@"completed"])) {
    return;
  }
  [[NSFileManager defaultManager] removeItemAtPath:[directory stringByAppendingPathComponent:@"downloads"] error:NULL];
}

+ (NSDictionary *)ownerRecordForCurrentProcess {
  int pid = [[NSProcessInfo processInfo] processIdentifier];
  NSMutableDictionary *owner = [NSMutableDictionary dictionary];
  [owner setObject:[NSNumber numberWithInt:pid] forKey:@"pid"];
  NSString *start = GPApplyOutcomeStartOfProcess(pid);
  if (start != nil) {
    [owner setObject:start forKey:@"processStart"];
  }
  return owner;
}

+ (BOOL)isDirectoryOwnedByAnotherProcess:(NSString *)directory {
  if ([directory length] == 0) {
    return NO;
  }

  NSDictionary *plan = GPApplyOutcomeLoadJSON([directory stringByAppendingPathComponent:GPApplyOutcomePlanFileName]);
  NSDictionary *execution = GPApplyOutcomeDictionaryValue([plan objectForKey:@"execution"]);
  NSDictionary *owner = GPApplyOutcomeDictionaryValue([execution objectForKey:@"owner"]);
  id pidValue = [owner objectForKey:@"pid"];
  int pid = [pidValue isKindOfClass:[NSNumber class]] ? [pidValue intValue] : 0;
  if (pid <= 0 || pid == [[NSProcessInfo processInfo] processIdentifier] || !GPApplyOutcomeProcessIsRunning(pid)) {
    return NO;
  }

  // Running, but perhaps another process that was given the same ID.
  NSString *recordedStart = GPApplyOutcomeStringValue([owner objectForKey:@"processStart"]);
  NSString *start = GPApplyOutcomeStartOfProcess(pid);
  return recordedStart == nil || start == nil || [recordedStart isEqualToString:start];
}

+ (BOOL)writePlan:(NSDictionary *)plan inDirectory:(NSString *)directory error:(NSError **)error {
  if (error != NULL) {
    *error = nil;
  }
  if (plan == nil || [directory length] == 0) {
    return NO;
  }

  NSMutableDictionary *owned = [NSMutableDictionary dictionaryWithDictionary:plan];
  NSMutableDictionary *execution = [NSMutableDictionary dictionary];
  [execution addEntriesFromDictionary:GPApplyOutcomeDictionaryValue([plan objectForKey:@"execution"])];
  [execution setObject:[self ownerRecordForCurrentProcess] forKey:@"owner"];
  [owned setObject:execution forKey:@"execution"];
  NSData *data = [NSJSONSerialization dataWithJSONObject:owned options:NSJSONWritingPrettyPrinted error:NULL];
  if (data == nil) {
    return NO;
  }

  [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
  intptr_t lock = 0;
  GPApplyOutcomeLockResult result = GPApplyOutcomeLock(directory, &lock);
  // Where nothing can be locked, no launch clears the directory either.
  // Otherwise one may be about to clear it, and this plan with it.
  if (result != GPApplyOutcomeLockTaken && result != GPApplyOutcomeLockUnsupported) {
    if (error != NULL) {
      NSString *message = result == GPApplyOutcomeLockBusy
        ? @"Another window is still clearing up an earlier update. Wait a moment, then check for updates again."
        : @"The folder for updates could not be locked. Wait a moment, then check for updates again.";
      NSDictionary *userInfo = [NSDictionary dictionaryWithObject:message forKey:NSLocalizedDescriptionKey];
      *error = [NSError errorWithDomain:@"GPUpdaterApplyOutcomeErrorDomain" code:1 userInfo:userInfo];
    }
    return NO;
  }
  // It can hold the arguments the app was started with.
  BOOL written = GPUpdaterWritePrivateData(data, [directory stringByAppendingPathComponent:GPApplyOutcomePlanFileName]);
  if (written) {
    // An earlier update's request would be taken for this one's.
    [self removeRequestInDirectory:directory];
  }
  GPApplyOutcomeUnlock(lock);
  return written;
}

+ (GPUpdaterApplyOutcome *)cleanUpAtLaunchInDirectory:(NSString *)directory {
  NSFileManager *fileManager = [NSFileManager defaultManager];
  if ([directory length] == 0 || ![fileManager fileExistsAtPath:directory]) {
    return nil;
  }

  // Without the lock nothing is cleared; the next launch does it.
  intptr_t lock = 0;
  if (GPApplyOutcomeLock(directory, &lock) != GPApplyOutcomeLockTaken) {
    return nil;
  }

  GPUpdaterApplyOutcome *failure = nil;
  if (![self isDirectoryOwnedByAnotherProcess:directory]) {
    GPUpdaterApplyOutcome *outcome = [self outcomeInDirectory:directory];
    BOOL finished = [outcome failed] || [[outcome status] isEqualToString:@"completed"];
    if (outcome != nil && !finished && GPApplyOutcomeRequestIsRecent(directory)) {
      // About to be applied: the app has only just quit for it.
    } else if (outcome != nil) {
      // Each run downloads to a folder of its own, so nothing else removes it.
      [outcome removeFinishedDownloadsInDirectory:directory];
      if ([outcome failed]) {
        failure = outcome;
      } else {
        [self clearDirectory:directory];
      }
    } else if (![fileManager fileExistsAtPath:[directory stringByAppendingPathComponent:GPApplyOutcomeRequestFileName]]) {
      // An update prepared in an earlier session but not installed: the user
      // chose Later on "Restart to Finish Updating" and then quit. It isn't
      // offered for restart now. The launch checks the feed again, so a newer
      // release is picked up and the download is verified against the feed
      // just before it's installed. So the old download and its state go.
      NSDictionary *state = GPApplyOutcomeLoadJSON([directory stringByAppendingPathComponent:GPApplyOutcomeStateFileName]);
      if ([GPApplyOutcomeStringValue([state objectForKey:@"status"]) isEqualToString:@"readyToApply"]) {
        [self clearDirectory:directory];
        [fileManager removeItemAtPath:[directory stringByAppendingPathComponent:@"downloads"] error:NULL];
      } else {
        // Preparing failed, needed the user, or was cut short.
        [self removeArgumentFilesInDirectory:directory];
      }
    } else if (!GPApplyOutcomeRequestIsRecent(directory)) {
      // Still marked as being applied. Whoever does that has read both.
      [self removeArgumentFilesInDirectory:directory];
    }
  }
  GPApplyOutcomeUnlock(lock);
  return failure;
}

+ (void)finishOutcomeInDirectory:(NSString *)directory {
  intptr_t lock = 0;
  if (GPApplyOutcomeLock(directory, &lock) == GPApplyOutcomeLockTaken && ![self isDirectoryOwnedByAnotherProcess:directory] && [[self outcomeInDirectory:directory] failed]) {
    [self clearDirectory:directory];
  }
  GPApplyOutcomeUnlock(lock);
}

// The plan and the AppImage scripts hold the arguments the app was started
// with. So do the temporary files a crash while writing them leaves behind.
+ (void)removeArgumentFilesInDirectory:(NSString *)directory {
  NSFileManager *fileManager = [NSFileManager defaultManager];
  NSString *downloads = [directory stringByAppendingPathComponent:@"downloads"];
  NSMutableArray *folders = [NSMutableArray arrayWithObject:directory];
  for (NSString *name in [fileManager contentsOfDirectoryAtPath:downloads error:NULL]) {
    [folders addObject:[downloads stringByAppendingPathComponent:name]];
  }
  for (NSString *folder in folders) {
    for (NSString *name in [fileManager contentsOfDirectoryAtPath:folder error:NULL]) {
      if ([name hasPrefix:GPApplyOutcomePlanFileName] || [name hasPrefix:GPApplyOutcomeScriptFileName]) {
        [fileManager removeItemAtPath:[folder stringByAppendingPathComponent:name] error:NULL];
      }
    }
  }
}

+ (void)clearDirectory:(NSString *)directory {
  if ([directory length] == 0) {
    return;
  }

  [self removeArgumentFilesInDirectory:directory];
  NSEnumerator *enumerator = [[NSArray arrayWithObjects:GPApplyOutcomeRequestFileName, GPApplyOutcomeStateFileName, nil] objectEnumerator];
  NSString *name = nil;
  while ((name = [enumerator nextObject]) != nil) {
    [[NSFileManager defaultManager] removeItemAtPath:[directory stringByAppendingPathComponent:name] error:NULL];
  }
}

- (void)dealloc {
  [_status release];
  [_version release];
  [_backend release];
  [_failureReason release];
  [_downloadURL release];
  [_logPath release];
  [super dealloc];
}

@end
