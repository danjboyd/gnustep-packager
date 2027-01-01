#import "GPStandardUpdaterController.h"
#import "GPUpdaterApplyOutcome.h"
#import "GPUpdaterUIShell.h"

static NSString * const GPUpdaterHelperPlanFormatVersion = @"1";
static NSString * const GPUpdaterHelperModePrepare = @"prepare";
static NSString * const GPUpdaterHelperModeApply = @"apply";
static NSString * const GPUpdaterHelperStatusPreparing = @"preparing";
static NSString * const GPUpdaterHelperStatusDownloading = @"downloading";
static NSString * const GPUpdaterHelperStatusReadyToApply = @"readyToApply";
static NSString * const GPUpdaterHelperStatusManualActionRequired = @"manualActionRequired";

@interface GPStandardUpdaterController () {
  BOOL _manualCheckInProgress;
  BOOL _prepareInProgress;
  NSTimer *_helperPollTimer;
  NSPanel *_progressPanel;
  NSTextField *_progressLabel;
  NSProgressIndicator *_progressIndicator;
  NSString *_activePlanPath;
  NSString *_activeStatePath;
  GPUpdateCheckResult *_pendingInstallResult;
}
- (NSString *)_resolvedHelperPath;
- (NSString *)_helperStateRoot;
- (NSString *)_writeHelperPlanForResult:(GPUpdateCheckResult *)result statePath:(NSString *)statePath error:(NSError **)error;
- (void)_presentAlertDeferred:(SEL)selector withObject:(id)object;
- (void)_presentUpdateAvailableForResult:(GPUpdateCheckResult *)result automaticCheck:(BOOL)automaticCheck;
- (void)_runUpdateAvailableAlert:(NSDictionary *)info;
- (void)_presentUpToDateDialog;
- (void)_runUpToDateAlert:(id)unused;
- (void)_presentCheckError:(NSError *)error;
- (void)_runCheckErrorAlert:(NSError *)error;
- (void)_presentInstallError:(NSError *)error;
- (void)_runInstallErrorAlert:(NSError *)error;
- (void)_runAlertWithTitle:(NSString *)title message:(NSString *)message;
- (void)_runRestartToFinishAlert:(id)unused;
- (void)_runManualUpdateAlert:(NSDictionary *)info;
- (void)_presentPreviousInstallOutcome;
- (void)_runInstallFailedAlert:(GPUpdaterApplyOutcome *)outcome;
- (void)_openReleaseNotesURL:(NSURL *)releaseNotesURL;
- (void)_beginPrepareForResult:(GPUpdateCheckResult *)result;
- (BOOL)_launchHelperMode:(NSString *)mode script:(NSString *)scriptPath;
- (void)_beginPollingHelperState;
- (void)_pollHelperState:(NSTimer *)timer;
- (void)_stopPollingHelperState;
- (void)_showProgressPanelWithMessage:(NSString *)message;
- (void)_dismissProgressPanel;
- (NSDictionary *)_loadHelperState;
@end

static NSString *GPUpdaterUIStringValue(id value) {
  return [value isKindOfClass:[NSString class]] ? value : nil;
}

static NSNumber *GPUpdaterUINumberValue(id value) {
  return [value isKindOfClass:[NSNumber class]] ? value : nil;
}

static NSDictionary *GPUpdaterUIDictionaryValue(id value) {
  return [value isKindOfClass:[NSDictionary class]] ? value : nil;
}

#if !defined(_WIN32) && !defined(__APPLE__)
// The first executable xdg-open on PATH. In an AppImage that is the bundled
// gp-bin/xdg-open, which restores the caller's environment before running
// the host's.
static NSString *GPUpdaterUIXDGOpenPath(void) {
  NSString *path = [[[NSProcessInfo processInfo] environment] objectForKey:@"PATH"];
  NSEnumerator *enumerator = [[path componentsSeparatedByString:@":"] objectEnumerator];
  NSString *directory = nil;
  while ((directory = [enumerator nextObject]) != nil) {
    if ([directory length] == 0) {
      continue;
    }
    NSString *candidate = [directory stringByAppendingPathComponent:@"xdg-open"];
    if ([[NSFileManager defaultManager] isExecutableFileAtPath:candidate]) {
      return candidate;
    }
  }
  return nil;
}
#endif

// Opens a URL with the system's handler. On win32, GNUstep's NSWorkspace
// can't open http(s) URLs, so ShellExecuteW does it. Elsewhere outside
// macOS it can't either: it looks for a GNUstep application or service for
// the URL, finds none, and shows "Unable to use Application or Service to
// open URL". xdg-open hands the URL to the desktop's browser instead.
static BOOL GPUpdaterUIOpenURL(NSURL *url) {
  if (url == nil) {
    return NO;
  }
#if defined(_WIN32)
  NSString *target = [url isFileURL] ? [[url path] stringByReplacingOccurrencesOfString:@"/" withString:@"\\"] : [url absoluteString];
  NSUInteger length = [target length];
  unichar *buffer = calloc(length + 1, sizeof(unichar));
  if (buffer == NULL) {
    return NO;
  }
  [target getCharacters:buffer];
  int opened = GPUpdaterUIShellOpen((const wchar_t *)buffer);
  free(buffer);
  return opened != 0;
#elif defined(__APPLE__)
  return [[NSWorkspace sharedWorkspace] openURL:url];
#else
  NSString *xdgOpen = GPUpdaterUIXDGOpenPath();
  if (xdgOpen != nil) {
    @try {
      [NSTask launchedTaskWithLaunchPath:xdgOpen arguments:[NSArray arrayWithObject:[url absoluteString]]];
      return YES;
    } @catch (NSException *exception) {
      NSLog(@"GPUpdaterUI: could not run %@: %@", xdgOpen, [exception reason]);
    }
  }
  return [[NSWorkspace sharedWorkspace] openURL:url];
#endif
}

// A failure reason closed with one period. The helper's reasons are
// usually full sentences already, so adding '.' blindly doubles it.
static NSString *GPUpdaterUISentence(NSString *text) {
  if ([text hasSuffix:@"."]) {
    return text;
  }
  return [NSString stringWithFormat:@"%@.", text];
}

// A path as the user's platform writes it: backslashes on Windows.
static NSString *GPUpdaterUIDisplayPath(NSString *path) {
#if defined(_WIN32)
  return [path stringByReplacingOccurrencesOfString:@"/" withString:@"\\"];
#else
  return path;
#endif
}

static NSDictionary *GPUpdaterUILoadJSONObject(NSString *path) {
  NSData *data = [NSData dataWithContentsOfFile:path];
  if (data == nil) {
    return nil;
  }

  NSError *error = nil;
  id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
  if (object == nil || error != nil || ![object isKindOfClass:[NSDictionary class]]) {
    return nil;
  }

  return (NSDictionary *)object;
}

@implementation GPStandardUpdaterController

@synthesize delegate = _delegate;
@synthesize updater = _updater;
@synthesize parentWindow = _parentWindow;
@synthesize helperPath = _helperPath;
@synthesize helperStateDirectory = _helperStateDirectory;
@synthesize showsUpToDateAlerts = _showsUpToDateAlerts;

- (instancetype)initWithUpdater:(GPUpdater *)updater {
  self = [super init];
  if (self != nil) {
    _updater = [updater retain];
    [_updater setDelegate:self];
    _showsUpToDateAlerts = YES;
    _manualCheckInProgress = NO;
    _prepareInProgress = NO;
    _helperPollTimer = nil;
    _progressPanel = nil;
    _progressLabel = nil;
    _progressIndicator = nil;
    _activePlanPath = nil;
    _activeStatePath = nil;
    _pendingInstallResult = nil;
  }
  return self;
}

- (instancetype)initWithPackagedConfiguration:(NSError **)error {
  GPUpdaterConfiguration *configuration = [GPUpdaterConfiguration packagedConfigurationWithError:error];
  if (configuration == nil) {
    return nil;
  }

  GPUpdater *updater = [[[GPUpdater alloc] initWithConfiguration:configuration] autorelease];
  return [self initWithUpdater:updater];
}

- (void)start {
  [self _presentPreviousInstallOutcome];
  [[self updater] start];
}

- (void)checkForUpdates:(id)sender {
  (void)sender;
  _manualCheckInProgress = YES;
  [[self updater] clearSkippedVersion];
  [[self updater] checkForUpdates];
}

- (void)updater:(GPUpdater *)updater didFinishUpdateCheck:(GPUpdateCheckResult *)result {
  (void)updater;
  BOOL automaticCheck = !_manualCheckInProgress;
  _manualCheckInProgress = NO;

  // A policy on this computer refused this version, and would again. Check
  // for Updates still offers it, with the reason.
  if (automaticCheck && [result hasUpdate] && [[self updater] policyRefusalForVersion:[result latestVersion]] != nil) {
    return;
  }

  if ([[self delegate] respondsToSelector:@selector(standardUpdaterController:shouldPresentResult:automaticCheck:)]) {
    if (![[self delegate] standardUpdaterController:self shouldPresentResult:result automaticCheck:automaticCheck]) {
      return;
    }
  }

  if ([result hasUpdate]) {
    [self _presentUpdateAvailableForResult:result automaticCheck:automaticCheck];
    return;
  }

  if ([result status] == GPUpdateCheckStatusSkipped && automaticCheck) {
    return;
  }

  if (!automaticCheck && [self showsUpToDateAlerts]) {
    [self _presentUpToDateDialog];
  }
}

- (void)updater:(GPUpdater *)updater didFailUpdateCheckWithError:(NSError *)error {
  (void)updater;
  BOOL manualCheck = _manualCheckInProgress;
  _manualCheckInProgress = NO;
  if (manualCheck) {
    [self _presentCheckError:error];
  }
}

- (NSString *)_resolvedHelperPath {
  if ([_helperPath length] > 0) {
    return _helperPath;
  }

  if ([[self delegate] respondsToSelector:@selector(helperPathForStandardUpdaterController:)]) {
    NSString *delegatePath = [[self delegate] helperPathForStandardUpdaterController:self];
    if ([delegatePath length] > 0) {
      return delegatePath;
    }
  }

  NSString *executablePath = [[NSBundle mainBundle] executablePath];
  if ([executablePath length] == 0) {
    NSArray *arguments = [[NSProcessInfo processInfo] arguments];
    executablePath = [arguments count] > 0 ? [arguments objectAtIndex:0] : nil;
  }

  if ([executablePath length] == 0) {
    return nil;
  }

  NSString *directory = [executablePath stringByDeletingLastPathComponent];
  NSArray *candidates = [NSArray arrayWithObjects:
    [directory stringByAppendingPathComponent:@"gp-update-helper"],
    [directory stringByAppendingPathComponent:@"gp-update-helper.exe"],
    [[directory stringByAppendingPathComponent:@"Helpers"] stringByAppendingPathComponent:@"gp-update-helper"],
    [[directory stringByAppendingPathComponent:@"Helpers"] stringByAppendingPathComponent:@"gp-update-helper.exe"],
    [[[directory stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"Helpers"] stringByAppendingPathComponent:@"gp-update-helper"],
    [[[directory stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"Helpers"] stringByAppendingPathComponent:@"gp-update-helper.exe"],
    nil
  ];

  NSEnumerator *enumerator = [candidates objectEnumerator];
  NSString *candidate = nil;
  while ((candidate = [enumerator nextObject]) != nil) {
    if ([[NSFileManager defaultManager] isExecutableFileAtPath:candidate]) {
      return candidate;
    }
  }

  return nil;
}

- (NSString *)_helperStateRoot {
  if ([_helperStateDirectory length] > 0) {
    return _helperStateDirectory;
  }

  NSString *packageIdentifier = [[[self updater] configuration] packageIdentifier];
  NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:@"gnustep-packager-updater"];
  return [root stringByAppendingPathComponent:packageIdentifier];
}

- (NSString *)_writeHelperPlanForResult:(GPUpdateCheckResult *)result statePath:(NSString *)statePath error:(NSError **)error {
  NSString *stateRoot = [self _helperStateRoot];
  [[NSFileManager defaultManager] createDirectoryAtPath:stateRoot withIntermediateDirectories:YES attributes:nil error:NULL];

  NSString *planPath = [stateRoot stringByAppendingPathComponent:@"update-plan.json"];
  GPUpdaterConfiguration *configuration = [[self updater] configuration];

  NSMutableDictionary *package = [NSMutableDictionary dictionary];
  [package setObject:[configuration packageIdentifier] forKey:@"id"];
  [package setObject:[configuration packageName] forKey:@"name"];
  [package setObject:[configuration displayName] forKey:@"displayName"];
  [package setObject:[configuration currentVersion] forKey:@"currentVersion"];
  [package setObject:[configuration backend] forKey:@"backend"];
  [package setObject:[configuration channel] forKey:@"channel"];
  if ([configuration publicEDKey] != nil) {
    [package setObject:[configuration publicEDKey] forKey:@"publicEDKey"];
  }

  NSMutableDictionary *release = [NSMutableDictionary dictionary];
  [release setObject:[result latestVersion] forKey:@"version"];
  if ([[result release] tag] != nil) {
    [release setObject:[[result release] tag] forKey:@"tag"];
  }
  if ([[result release] releaseNotesURL] != nil) {
    [release setObject:[[[result release] releaseNotesURL] absoluteString] forKey:@"releaseNotesUrl"];
  }

  GPUpdateAsset *asset = [result asset];
  NSMutableDictionary *assetDictionary = [NSMutableDictionary dictionary];
  [assetDictionary setObject:[asset backend] forKey:@"backend"];
  if ([asset kind] != nil) {
    [assetDictionary setObject:[asset kind] forKey:@"kind"];
  }
  [assetDictionary setObject:[asset name] forKey:@"name"];
  [assetDictionary setObject:[[asset URL] absoluteString] forKey:@"url"];
  [assetDictionary setObject:[NSNumber numberWithUnsignedLongLong:[asset sizeBytes]] forKey:@"sizeBytes"];
  if ([asset platform] != nil) {
    [assetDictionary setObject:[asset platform] forKey:@"platform"];
  }
  if ([asset SHA256] != nil) {
    [assetDictionary setObject:[asset SHA256] forKey:@"sha256"];
  }
  if ([asset installScope] != nil) {
    [assetDictionary setObject:[asset installScope] forKey:@"installScope"];
  }
  if ([asset installerVersion] != nil) {
    [assetDictionary setObject:[asset installerVersion] forKey:@"msiVersion"];
  }
  if ([asset updateInformation] != nil) {
    [assetDictionary setObject:[asset updateInformation] forKey:@"updateInformation"];
  }
  if ([asset edSignature] != nil) {
    [assetDictionary setObject:[asset edSignature] forKey:@"edSignature"];
  }
  if ([asset versionSignature] != nil) {
    [assetDictionary setObject:[asset versionSignature] forKey:@"versionSignature"];
  }
  if ([asset zsyncURL] != nil) {
    NSDictionary *zsync = [NSDictionary dictionaryWithObject:[[asset zsyncURL] absoluteString] forKey:@"url"];
    [assetDictionary setObject:zsync forKey:@"zsync"];
  }

  NSString *executablePath = [[NSBundle mainBundle] executablePath];
  if ([executablePath length] == 0) {
    NSArray *arguments = [[NSProcessInfo processInfo] arguments];
    executablePath = [arguments count] > 0 ? [arguments objectAtIndex:0] : nil;
  }

  // Relaunched after the update: the package's launcher when it has one
  // (it sets up the environment the app runs in), else this executable.
  NSString *relaunchPath = [configuration relaunchExecutablePath];
  if ([relaunchPath length] == 0) {
    relaunchPath = executablePath;
  }

  NSMutableDictionary *execution = [NSMutableDictionary dictionary];
  [execution setObject:statePath forKey:@"stateFile"];
  [execution setObject:stateRoot forKey:@"workingRoot"];
#if !defined(_WIN32)
  [execution setObject:GPUpdaterLaunchArguments() forKey:@"relaunchArguments"];
#endif
  if ([relaunchPath length] > 0) {
    [execution setObject:relaunchPath forKey:@"relaunchExecutablePath"];
  }

  NSMutableDictionary *linuxInfo = [NSMutableDictionary dictionary];
  NSDictionary *environment = [[NSProcessInfo processInfo] environment];
  NSString *appImagePath = GPUpdaterUIStringValue([environment objectForKey:@"APPIMAGE"]);
  if ([appImagePath length] > 0) {
    [linuxInfo setObject:appImagePath forKey:@"currentAppImagePath"];
  }
  if ([linuxInfo count] > 0) {
    [execution setObject:linuxInfo forKey:@"linux"];
  }

  NSMutableDictionary *plan = [NSMutableDictionary dictionary];
  [plan setObject:[NSNumber numberWithInteger:[GPUpdaterHelperPlanFormatVersion integerValue]] forKey:@"formatVersion"];
  [plan setObject:package forKey:@"package"];
  [plan setObject:release forKey:@"release"];
  [plan setObject:assetDictionary forKey:@"asset"];
  [plan setObject:execution forKey:@"execution"];

  if ([executablePath length] > 0) {
    [plan setObject:executablePath forKey:@"currentExecutablePath"];
  }

  if (![GPUpdaterApplyOutcome writePlan:plan inDirectory:stateRoot error:error]) {
    return nil;
  }

  return planPath;
}

// Every alert is run from a fresh run-loop pass, not from the callback that
// decided to show it. On the GNUstep win32 backend, runModal entered from
// a performSelectorOnMainThread: callback (how GPUpdater delivers check
// results) never paints: the alert shows its caption but no text and no
// buttons. The helper-poll timer callback had the same problem.
- (void)_presentAlertDeferred:(SEL)selector withObject:(id)object {
  [self performSelector:selector withObject:object afterDelay:0.0];
}

- (void)_presentUpdateAvailableForResult:(GPUpdateCheckResult *)result automaticCheck:(BOOL)automaticCheck {
  NSDictionary *info = [NSDictionary dictionaryWithObjectsAndKeys:
    result, @"result",
    [NSNumber numberWithBool:automaticCheck], @"automaticCheck",
    nil];
  [self _presentAlertDeferred:@selector(_runUpdateAvailableAlert:) withObject:info];
}

- (void)_runUpdateAvailableAlert:(NSDictionary *)info {
  GPUpdateCheckResult *result = [info objectForKey:@"result"];
  BOOL automaticCheck = [[info objectForKey:@"automaticCheck"] boolValue];
  NSString *title = nil;
  NSString *message = nil;

  if ([[self delegate] respondsToSelector:@selector(standardUpdaterController:titleForResult:automaticCheck:)]) {
    title = [[self delegate] standardUpdaterController:self titleForResult:result automaticCheck:automaticCheck];
  }
  if ([[self delegate] respondsToSelector:@selector(standardUpdaterController:messageForResult:automaticCheck:)]) {
    message = [[self delegate] standardUpdaterController:self messageForResult:result automaticCheck:automaticCheck];
  }

  if ([title length] == 0) {
    title = [NSString stringWithFormat:@"%@ %@ is available", [[[self updater] configuration] displayName], [result latestVersion]];
  }
  if ([message length] == 0) {
    message = [NSString stringWithFormat:@"You are currently running %@.", [result currentVersion]];
  }
  NSString *refusal = [[self updater] policyRefusalForVersion:[result latestVersion]];
  if (refusal != nil) {
    message = [message stringByAppendingFormat:@"\n\nIt could not be installed last time: %@", GPUpdaterUISentence(refusal)];
  }

  // GNUstep's alert panel shows at most three buttons. With release notes,
  // the third is "More...", which offers View Changes and Skip This Version.
  BOOL hasReleaseNotes = [[[result release] releaseNotesURL] absoluteString] != nil;
  while (YES) {
    NSAlert *alert = [[[NSAlert alloc] init] autorelease];
    [alert setMessageText:title];
    [alert setInformativeText:message];
    [alert addButtonWithTitle:@"Install Update"];
    [alert addButtonWithTitle:@"Later"];
    [alert addButtonWithTitle:(hasReleaseNotes ? @"More..." : @"Skip This Version")];

    NSInteger response = [alert runModal];
    if (response == NSAlertFirstButtonReturn) {
      [[self updater] clearSkippedVersion];
      [self _beginPrepareForResult:result];
      return;
    }

    if (response != NSAlertThirdButtonReturn) {
      return;
    }

    if (!hasReleaseNotes) {
      [[self updater] skipVersion:[result latestVersion]];
      return;
    }

    NSAlert *more = [[[NSAlert alloc] init] autorelease];
    [more setMessageText:title];
    [more setInformativeText:[NSString stringWithFormat:@"See what changed in %@, or skip it until a newer version is available.", [result latestVersion]]];
    [more addButtonWithTitle:@"View Changes"];
    [more addButtonWithTitle:@"Back"];
    [more addButtonWithTitle:@"Skip This Version"];
    NSInteger moreResponse = [more runModal];
    if (moreResponse == NSAlertFirstButtonReturn) {
      [self _openReleaseNotesURL:[[result release] releaseNotesURL]];
    } else if (moreResponse == NSAlertThirdButtonReturn) {
      [[self updater] skipVersion:[result latestVersion]];
      return;
    }
  }
}

- (void)_presentUpToDateDialog {
  [self _presentAlertDeferred:@selector(_runUpToDateAlert:) withObject:nil];
}

- (void)_runUpToDateAlert:(id)unused {
  (void)unused;
  NSAlert *alert = [[[NSAlert alloc] init] autorelease];
  [alert setMessageText:[NSString stringWithFormat:@"%@ is up to date", [[[self updater] configuration] displayName]]];
  [alert setInformativeText:[NSString stringWithFormat:@"You are already running %@.", [[[self updater] configuration] currentVersion]]];
  [alert addButtonWithTitle:@"OK"];
  [alert runModal];
}

- (void)_presentCheckError:(NSError *)error {
  [self _presentAlertDeferred:@selector(_runCheckErrorAlert:) withObject:error];
}

- (void)_runCheckErrorAlert:(NSError *)error {
  [self _runAlertWithTitle:@"Update Check Failed"
                   message:(error != nil ? [error localizedDescription] : @"The update check failed.")];
}

// For everything after Install Update: the check itself has succeeded.
- (void)_presentInstallError:(NSError *)error {
  [self _presentAlertDeferred:@selector(_runInstallErrorAlert:) withObject:error];
}

- (void)_runInstallErrorAlert:(NSError *)error {
  [self _runAlertWithTitle:@"Update Not Installed"
                   message:(error != nil ? [error localizedDescription] : @"The update could not be installed.")];
}

- (void)_runAlertWithTitle:(NSString *)title message:(NSString *)message {
  NSAlert *alert = [[[NSAlert alloc] init] autorelease];
  [alert setMessageText:title];
  [alert setInformativeText:message];
  [alert addButtonWithTitle:@"OK"];
  [alert runModal];
}

- (void)_openReleaseNotesURL:(NSURL *)releaseNotesURL {
  if (releaseNotesURL == nil) {
    return;
  }

  if ([[self delegate] respondsToSelector:@selector(standardUpdaterController:openReleaseNotesURL:)]) {
    [[self delegate] standardUpdaterController:self openReleaseNotesURL:releaseNotesURL];
    return;
  }

  GPUpdaterUIOpenURL(releaseNotesURL);
}

- (void)_beginPrepareForResult:(GPUpdateCheckResult *)result {
  NSString *helperPath = [self _resolvedHelperPath];
  if ([helperPath length] == 0) {
    NSError *error = [NSError errorWithDomain:@"GPUpdaterUIErrorDomain"
                                         code:1
                                     userInfo:[NSDictionary dictionaryWithObject:@"gp-update-helper was not found near the app bundle. Set GPStandardUpdaterController.helperPath or implement the delegate helper-path override." forKey:NSLocalizedDescriptionKey]];
    [self _presentInstallError:error];
    return;
  }

  NSString *stateRoot = [self _helperStateRoot];
  if ([stateRoot length] == 0) {
    // NSTemporaryDirectory() is nil when it can't be made private to the user.
    NSError *error = [NSError errorWithDomain:@"GPUpdaterUIErrorDomain"
                                         code:5
                                     userInfo:[NSDictionary dictionaryWithObject:@"There is no private folder to download the update to." forKey:NSLocalizedDescriptionKey]];
    [self _presentInstallError:error];
    return;
  }
  [[NSFileManager defaultManager] createDirectoryAtPath:stateRoot withIntermediateDirectories:YES attributes:nil error:NULL];

  NSString *statePath = [stateRoot stringByAppendingPathComponent:@"update-state.json"];
  NSError *planError = nil;
  NSString *planPath = [self _writeHelperPlanForResult:result statePath:statePath error:&planError];
  if ([planPath length] == 0) {
    NSError *error = planError != nil ? planError : [NSError errorWithDomain:@"GPUpdaterUIErrorDomain"
                                         code:2
                                     userInfo:[NSDictionary dictionaryWithObject:@"The helper plan could not be written to disk." forKey:NSLocalizedDescriptionKey]];
    [self _presentInstallError:error];
    return;
  }

  [_pendingInstallResult release];
  _pendingInstallResult = [result retain];

  [_activePlanPath release];
  _activePlanPath = [planPath copy];
  [_activeStatePath release];
  _activeStatePath = [statePath copy];

  _prepareInProgress = YES;
  [self _showProgressPanelWithMessage:@"Preparing update..."];
  if (![self _launchHelperMode:GPUpdaterHelperModePrepare script:nil]) {
    [self _dismissProgressPanel];
    _prepareInProgress = NO;
    return;
  }
  [self _beginPollingHelperState];
}

- (BOOL)_launchHelperMode:(NSString *)mode script:(NSString *)scriptPath {
  NSString *helperPath = [self _resolvedHelperPath];
  if ([helperPath length] == 0) {
    return NO;
  }

  NSMutableArray *arguments = [NSMutableArray arrayWithObjects:@"--mode", mode, @"--plan", _activePlanPath, @"--state-file", _activeStatePath, nil];
  NSString *pidString = [NSString stringWithFormat:@"%d", [[NSProcessInfo processInfo] processIdentifier]];
  NSString *launchPath = helperPath;
  if ([mode isEqualToString:GPUpdaterHelperModeApply]) {
    [arguments addObject:@"--wait-pid"];
    [arguments addObject:pidString];

    // An AppImage update is applied by the script the helper prepared,
    // with the system's shell: the helper is inside the AppImage, whose
    // mount goes when the app quits.
    if ([scriptPath length] > 0) {
      launchPath = @"/bin/sh";
      arguments = [NSMutableArray arrayWithObjects:scriptPath, pidString, nil];
    }
  }

  @try {
    [NSTask launchedTaskWithLaunchPath:launchPath arguments:arguments];
  } @catch (NSException *exception) {
    NSDictionary *userInfo = [NSDictionary dictionaryWithObject:[exception reason] forKey:NSLocalizedDescriptionKey];
    NSError *error = [NSError errorWithDomain:@"GPUpdaterUIErrorDomain" code:3 userInfo:userInfo];
    [self _stopPollingHelperState];
    [self _dismissProgressPanel];
    [self _presentInstallError:error];
    return NO;
  }

  return YES;
}

- (void)_beginPollingHelperState {
  [self _stopPollingHelperState];
  _helperPollTimer = [[NSTimer scheduledTimerWithTimeInterval:0.5
                                                       target:self
                                                     selector:@selector(_pollHelperState:)
                                                     userInfo:nil
                                                      repeats:YES] retain];
}

- (void)_pollHelperState:(NSTimer *)timer {
  (void)timer;
  NSDictionary *state = [self _loadHelperState];
  if (state == nil) {
    return;
  }

  NSString *status = GPUpdaterUIStringValue([state objectForKey:@"status"]);
  NSString *message = GPUpdaterUIStringValue([state objectForKey:@"message"]);
  NSDictionary *progress = GPUpdaterUIDictionaryValue([state objectForKey:@"progress"]);
  NSNumber *fraction = GPUpdaterUINumberValue([progress objectForKey:@"fractionCompleted"]);

  if ([message length] > 0 && _progressLabel != nil) {
    [_progressLabel setStringValue:message];
  }

  if (fraction != nil && _progressIndicator != nil) {
    [_progressIndicator setIndeterminate:NO];
    [_progressIndicator setDoubleValue:([fraction doubleValue] * 100.0)];
  } else if (_progressIndicator != nil) {
    [_progressIndicator setIndeterminate:YES];
    [_progressIndicator startAnimation:self];
  }

  if ([status isEqualToString:GPUpdaterHelperStatusPreparing] || [status isEqualToString:GPUpdaterHelperStatusDownloading]) {
    return;
  }

  [self _stopPollingHelperState];
  [self _dismissProgressPanel];
  _prepareInProgress = NO;

  if ([status isEqualToString:GPUpdaterHelperStatusReadyToApply]) {
    [self _presentAlertDeferred:@selector(_runRestartToFinishAlert:) withObject:nil];
    return;
  }

  if ([status isEqualToString:GPUpdaterHelperStatusManualActionRequired]) {
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    NSString *downloadedPath = GPUpdaterUIStringValue([state objectForKey:@"downloadedPath"]);
    if ([message length] > 0) {
      [info setObject:message forKey:@"message"];
    }
    if ([downloadedPath length] > 0) {
      [info setObject:downloadedPath forKey:@"downloadedPath"];
    }
    [self _presentAlertDeferred:@selector(_runManualUpdateAlert:) withObject:info];
    return;
  }

  NSString *errorMessage = message;
  NSDictionary *errorDictionary = GPUpdaterUIDictionaryValue([state objectForKey:@"error"]);
  if ([errorMessage length] == 0) {
    errorMessage = GPUpdaterUIStringValue([errorDictionary objectForKey:@"message"]);
  }
  if ([errorMessage length] == 0) {
    errorMessage = @"The update helper reported a failure.";
  }

  NSError *error = [NSError errorWithDomain:@"GPUpdaterUIErrorDomain"
                                       code:4
                                   userInfo:[NSDictionary dictionaryWithObject:errorMessage forKey:NSLocalizedDescriptionKey]];
  [self _presentInstallError:error];
}

- (void)_runRestartToFinishAlert:(id)unused {
  (void)unused;
  NSAlert *alert = [[[NSAlert alloc] init] autorelease];
  [alert setMessageText:@"Restart to Finish Updating"];
  [alert setInformativeText:@"The update is ready to install. Restart the app now to apply it."];
  [alert addButtonWithTitle:@"Restart and Install"];
  [alert addButtonWithTitle:@"Later"];
  if ([alert runModal] == NSAlertFirstButtonReturn) {
    // Recorded so the next launch can say what became of the install,
    // which happens after the app has quit.
    GPUpdateAsset *asset = [_pendingInstallResult asset];
    NSString *scriptPath = nil;
    NSError *error = nil;
    if (![GPUpdaterApplyOutcome claimInstallInDirectory:[self _helperStateRoot]
                                                version:[_pendingInstallResult latestVersion]
                                                backend:[asset backend]
                                            downloadURL:[asset URL]
                                                 script:&scriptPath
                                                  error:&error]) {
      [self _presentInstallError:error];
      return;
    }
    // If the helper could not start, stay open so its error alert shows.
    if ([self _launchHelperMode:GPUpdaterHelperModeApply script:scriptPath]) {
      [[NSApplication sharedApplication] terminate:nil];
    } else {
      [GPUpdaterApplyOutcome removeRequestInDirectory:[self _helperStateRoot]];
    }
  }
}

// An update is installed after the app quits, and when installing fails
// (msiexec refuses, the AppImage can't be replaced) the version still there
// is started again, and reports it here.
- (void)_presentPreviousInstallOutcome {
  // An app that runs a process for each window shares the state directory
  // between them, so this leaves alone an update another of them has begun.
  GPUpdaterApplyOutcome *outcome = [GPUpdaterApplyOutcome cleanUpAtLaunchInDirectory:[self _helperStateRoot]];
  if (outcome == nil) {
    return;
  }

  [[self updater] recordFailedInstall:outcome];
  [self _presentAlertDeferred:@selector(_runInstallFailedAlert:) withObject:outcome];
}

- (void)_runInstallFailedAlert:(GPUpdaterApplyOutcome *)outcome {
  NSString *displayName = [[[self updater] configuration] displayName];
  NSString *version = [outcome version];
  BOOL msi = [[outcome backend] isEqualToString:@"msi"];
  NSString *installer = msi ? @"installer" : @"AppImage";
  // The policy that refused the installer refuses it opened by hand too.
  NSURL *downloadURL = [outcome refusedByPolicy] ? nil : [outcome downloadURL];

  NSMutableString *message = [NSMutableString string];
  if ([version length] > 0) {
    [message appendFormat:@"%@ %@ was not installed: %@", displayName, version, GPUpdaterUISentence([outcome failureReason])];
  } else {
    [message appendFormat:@"The update was not installed: %@", GPUpdaterUISentence([outcome failureReason])];
  }
  if (downloadURL != nil) {
    [message appendFormat:@"\n\nYou can download the %@ and install it yourself.", installer];
  }
  if ([[outcome logPath] length] > 0) {
    [message appendFormat:@"\n\nDetails: %@", GPUpdaterUIDisplayPath([outcome logPath])];
  }

  NSAlert *alert = [[[NSAlert alloc] init] autorelease];
  [alert setMessageText:@"Update Not Installed"];
  [alert setInformativeText:message];
  if (downloadURL != nil) {
    [alert addButtonWithTitle:(msi ? @"Download Installer" : @"Download AppImage")];
  }
  [alert addButtonWithTitle:@"OK"];
  NSInteger response = [alert runModal];
  [GPUpdaterApplyOutcome finishOutcomeInDirectory:[self _helperStateRoot]];
  if (downloadURL != nil && response == NSAlertFirstButtonReturn) {
    GPUpdaterUIOpenURL(downloadURL);
  }
}

- (void)_runManualUpdateAlert:(NSDictionary *)info {
  NSString *message = [info objectForKey:@"message"];
  NSString *downloadedPath = [info objectForKey:@"downloadedPath"];
  NSAlert *alert = [[[NSAlert alloc] init] autorelease];
  [alert setMessageText:@"Manual Update Required"];
  if ([message length] == 0) {
    message = @"The update was downloaded, but the current AppImage location is not writable.";
  }
  [alert setInformativeText:message];
  if ([downloadedPath length] > 0) {
    [alert addButtonWithTitle:@"Open Download"];
  }
  [alert addButtonWithTitle:@"OK"];
  if ([alert runModal] == NSAlertFirstButtonReturn && [downloadedPath length] > 0) {
    [[NSWorkspace sharedWorkspace] openFile:downloadedPath];
  }
}

- (void)_stopPollingHelperState {
  [_helperPollTimer invalidate];
  [_helperPollTimer release];
  _helperPollTimer = nil;
}

- (void)_showProgressPanelWithMessage:(NSString *)message {
  [self _dismissProgressPanel];

  NSRect frame = NSMakeRect(0, 0, 420, 120);
  _progressPanel = [[NSPanel alloc] initWithContentRect:frame
                                              styleMask:(NSTitledWindowMask)
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
  [_progressPanel setTitle:@"Installing Update"];

  NSView *contentView = [_progressPanel contentView];

  _progressLabel = [[NSTextField alloc] initWithFrame:NSMakeRect(20, 68, 380, 22)];
  // A plain label: selectable, it becomes the panel's first responder and
  // draws its text as selected (WinUITheme).
  [_progressLabel setEditable:NO];
  [_progressLabel setSelectable:NO];
  [_progressLabel setRefusesFirstResponder:YES];
  [_progressLabel setBordered:NO];
  [_progressLabel setBezeled:NO];
  [_progressLabel setDrawsBackground:NO];
  [_progressLabel setStringValue:message];
  [contentView addSubview:_progressLabel];

  _progressIndicator = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(20, 34, 380, 20)];
  [_progressIndicator setIndeterminate:YES];
  [_progressIndicator setMinValue:0.0];
  [_progressIndicator setMaxValue:100.0];
  [_progressIndicator startAnimation:self];
  [contentView addSubview:_progressIndicator];

  [_progressPanel center];
  [_progressPanel makeKeyAndOrderFront:nil];
}

- (void)_dismissProgressPanel {
  [_progressPanel orderOut:nil];
  [_progressIndicator stopAnimation:nil];
  [_progressIndicator release];
  [_progressLabel release];
  [_progressPanel release];
  _progressIndicator = nil;
  _progressLabel = nil;
  _progressPanel = nil;
}

- (NSDictionary *)_loadHelperState {
  if ([_activeStatePath length] == 0) {
    return nil;
  }

  return GPUpdaterUILoadJSONObject(_activeStatePath);
}

- (void)dealloc {
  [_updater release];
  [_helperPath release];
  [_helperStateDirectory release];
  [_helperPollTimer invalidate];
  [_helperPollTimer release];
  [_activePlanPath release];
  [_activeStatePath release];
  [_pendingInstallResult release];
  [self _dismissProgressPanel];
  [super dealloc];
}

@end
