#import <Foundation/Foundation.h>

// What became of the last update the app quit to install. The update is
// applied after the app has quit (by gp-update-helper, apply-msi.cmd or
// apply-appimage.sh), which then starts the app again, whether or not it
// worked, so the app learns of a failure at its next launch, from the
// helper's state file.
//
// Before quitting to install, the app records the request beside the
// state file (apply-request.json). At launch, an outcome exists only when
// such a request does, so a failure the app already showed while preparing
// is not shown twice.
@interface GPUpdaterApplyOutcome : NSObject
// The helper status: "completed", "failed", "readyToApply" (the app did
// not quit) and so on.
@property (nonatomic, readonly, copy) NSString *status;
@property (nonatomic, readonly, copy) NSString *version;
@property (nonatomic, readonly, copy) NSString *backend;
// Why the update was not installed, in plain words; nil unless it failed.
@property (nonatomic, readonly, copy) NSString *failureReason;
// msiexec's exit code when the MSI install failed, else 0.
@property (nonatomic, readonly) NSInteger installerExitCode;
// Where to download the update by hand, and the installer's log, if any.
@property (nonatomic, readonly, retain) NSURL *downloadURL;
@property (nonatomic, readonly, copy) NSString *logPath;
- (BOOL)failed;
// A policy on this computer doesn't allow the install (msiexec's 1625 or
// 1260), so trying it again won't help until an administrator changes that.
- (BOOL)refusedByPolicy;

// Records, in the helper's state directory, that the app is quitting to
// install this update.
+ (BOOL)recordRequestInDirectory:(NSString *)directory
                         version:(NSString *)version
                         backend:(NSString *)backend
                     downloadURL:(NSURL *)downloadURL;

// Call it just before quitting to install. Checks, under the lock, that the
// prepared update is this process's own and complete, then records the
// request. When another window has started an update since, it returns NO with
// an error to show, and the app must not quit. For an AppImage, script is what
// to run with /bin/sh, with this process's ID as its argument.
+ (BOOL)claimInstallInDirectory:(NSString *)directory
                        version:(NSString *)version
                        backend:(NSString *)backend
                    downloadURL:(NSURL *)downloadURL
                         script:(NSString **)script
                          error:(NSError **)error;

// Forgets the request, when the app did not quit after all.
+ (void)removeRequestInDirectory:(NSString *)directory;

// The outcome of the recorded request, or nil when there is none or the
// update is still being applied.
+ (instancetype)outcomeInDirectory:(NSString *)directory;

// Removes the helper's downloads from its state directory when this outcome
// is final: installed or failed. Any other outcome leaves them, as something
// may still be using them. Call it at launch, before checking for updates.
- (void)removeFinishedDownloadsInDirectory:(NSString *)directory;

// Identifies this process, as a dictionary for the helper plan's
// execution.owner: the app process that is preparing the update.
+ (NSDictionary *)ownerRecordForCurrentProcess;

// YES while another running process owns the update in the directory. An app
// that runs a process for each window shares one directory between them, and
// a new process must leave an update the others may be about to install.
// NO when the owner has exited, is this process, or was not recorded.
+ (BOOL)isDirectoryOwnedByAnotherProcess:(NSString *)directory;

// Writes the helper's plan to update-plan.json, with this process as its
// owner, and forgets any earlier request. NO, with nothing in the directory
// changed, when it could not be written. The error says so when the
// directory couldn't be locked, and trying again later can work; else it's nil.
+ (BOOL)writePlan:(NSDictionary *)plan inDirectory:(NSString *)directory error:(NSError **)error;

// Clears up at launch what an earlier session left in the directory, and
// returns a failed install to report, or nil. Call finishOutcomeInDirectory:
// once it's reported. Does nothing while another running process owns the
// update.
+ (GPUpdaterApplyOutcome *)cleanUpAtLaunchInDirectory:(NSString *)directory;

// Forgets a reported failure, unless another process has begun a new update
// in the directory since.
+ (void)finishOutcomeInDirectory:(NSString *)directory;

// Forgets the request and the helper's state, once the outcome is dealt
// with.
+ (void)clearDirectory:(NSString *)directory;
@end

// An msiexec exit code in plain words, such as "Windows Installer is
// turned off on this computer by policy" for 1625.
NSString *GPUpdaterDescribeMSIExitCode(NSInteger code);
