#import "GPUpdater.h"
#import "GPUpdaterApplyOutcome.h"
#import "GPUpdaterDownload.h"
#include <string.h>
#include <stdlib.h>

// Captured only on the startup thread, then immutable for the process lifetime.
static NSArray *GPLaunchArguments;

BOOL GPUpdaterRelaunchArgumentsAreValid(NSArray *arguments) {
  if (![arguments isKindOfClass:[NSArray class]] || [arguments count] > 128) return NO;
  NSUInteger total = 0;
  for (id argument in arguments) {
    if (![argument isKindOfClass:[NSString class]]) return NO;
    NSData *bytes = [argument dataUsingEncoding:NSUTF8StringEncoding];
    if (bytes == nil || [bytes length] > 32768 ||
        memchr([bytes bytes], 0, [bytes length]) != NULL) return NO;
    total += [bytes length] + 1;
    if (total > 65536) return NO;
  }
  return YES;
}

BOOL GPUpdaterCaptureLaunchArguments(int argc, const char *const *argv) {
  if (GPLaunchArguments != nil || argc < 1 || argc > 129 || argv == NULL || argv[0] == NULL) return NO;
  // AppRun puts the package's own launch arguments first, on every start, and
  // says how many. Keeping them would repeat them after each update.
  int first = 1;
#if !defined(_WIN32)
  const char *count = getenv("GP_LAUNCHER_ARGUMENT_COUNT");
  if (count != NULL) {
    char *end = NULL;
    long packaged = strtol(count, &end, 10);
    BOOL valid = count[0] >= '0' && count[0] <= '9' && *end == '\0' && packaged < argc;
    // Not for the programs this app starts. NSTask passes on the copy
    // GNUstep made of the environment at startup.
    [[NSProcessInfo processInfo] setValue:nil inEnvironment:@"GP_LAUNCHER_ARGUMENT_COUNT"];
    unsetenv("GP_LAUNCHER_ARGUMENT_COUNT");
    if (!valid) return NO;
    first += (int)packaged;
  }
#endif
  NSMutableArray *arguments = [NSMutableArray array];
  for (int i = first; i < argc; ++i) {
    if (argv[i] == NULL || strlen(argv[i]) > 32768) return NO;
    NSString *argument = [NSString stringWithUTF8String:argv[i]];
    if (argument == nil) return NO;
    [arguments addObject:argument];
  }
  if (!GPUpdaterRelaunchArgumentsAreValid(arguments)) return NO;
  GPLaunchArguments = [arguments copy];
  return YES;
}

NSArray *GPUpdaterLaunchArguments(void) {
  // Consumers not yet adopting startup capture keep the historical empty vector.
  return GPLaunchArguments ?: [NSArray array];
}

#include <string.h>

static NSString * const GPUpdaterErrorDomain = @"GPUpdaterErrorDomain";
static NSString * const GPUpdaterRuntimeConfigRelativePath = @"metadata/updates/gnustep-packager-update.json";
static NSString * const GPUpdaterAppImageRuntimeConfigRelativePath = @"usr/metadata/updates/gnustep-packager-update.json";

typedef NS_ENUM(NSInteger, GPUpdaterErrorCode) {
  GPUpdaterErrorInvalidConfiguration = 1,
  GPUpdaterErrorConfigurationNotFound = 2,
  GPUpdaterErrorFeedLoadFailed = 3,
  GPUpdaterErrorFeedParseFailed = 4,
  GPUpdaterErrorNoAssetForPlatform = 5
};

@interface GPUpdateAsset ()
@property (nonatomic, readwrite, copy) NSString *backend;
@property (nonatomic, readwrite, copy) NSString *platform;
@property (nonatomic, readwrite, copy) NSString *kind;
@property (nonatomic, readwrite, copy) NSString *name;
@property (nonatomic, readwrite, retain) NSURL *URL;
@property (nonatomic, readwrite, copy) NSString *SHA256;
@property (nonatomic, readwrite) unsigned long long sizeBytes;
@property (nonatomic, readwrite, copy) NSString *installScope;
@property (nonatomic, readwrite, copy) NSString *installerVersion;
@property (nonatomic, readwrite, copy) NSString *updateInformation;
@property (nonatomic, readwrite, retain) NSURL *zsyncURL;
@property (nonatomic, readwrite, copy) NSString *edSignature;
@property (nonatomic, readwrite, copy) NSString *versionSignature;
@end

@interface GPUpdateRelease ()
@property (nonatomic, readwrite, copy) NSString *version;
@property (nonatomic, readwrite, copy) NSString *tag;
@property (nonatomic, readwrite, retain) NSURL *releaseNotesURL;
@property (nonatomic, readwrite, retain) NSArray *assets;
@end

@interface GPUpdateCheckResult ()
@property (nonatomic, readwrite) GPUpdateCheckStatus status;
@property (nonatomic, readwrite, copy) NSString *currentVersion;
@property (nonatomic, readwrite, copy) NSString *latestVersion;
@property (nonatomic, readwrite, retain) GPUpdateRelease *release;
@property (nonatomic, readwrite, retain) GPUpdateAsset *asset;
@end

@interface GPUpdaterConfiguration ()
@property (nonatomic, readwrite, copy) NSString *packageIdentifier;
@property (nonatomic, readwrite, copy) NSString *packageName;
@property (nonatomic, readwrite, copy) NSString *displayName;
@property (nonatomic, readwrite, copy) NSString *currentVersion;
@property (nonatomic, readwrite, copy) NSString *backend;
@property (nonatomic, readwrite, copy) NSString *channel;
@property (nonatomic, readwrite, retain) NSURL *feedURL;
@property (nonatomic, readwrite) NSTimeInterval minimumCheckInterval;
@property (nonatomic, readwrite) NSTimeInterval startupDelay;
@property (nonatomic, readwrite, copy) NSString *publicEDKey;
@property (nonatomic, readwrite, copy) NSString *launcherRelativePath;
@property (nonatomic, readwrite, copy) NSString *relaunchExecutablePath;
@end

@interface GPUpdaterDefaultsStore : NSObject {
  NSUserDefaults *_defaults;
  NSString *_prefix;
}
- (instancetype)initWithPackageIdentifier:(NSString *)packageIdentifier;
- (NSDate *)lastCheckDate;
- (void)setLastCheckDate:(NSDate *)date;
- (BOOL)automaticallyChecksForUpdates;
- (void)setAutomaticallyChecksForUpdates:(BOOL)enabled;
- (NSString *)skippedVersion;
- (void)setSkippedVersion:(NSString *)version;
- (NSString *)refusedVersion;
- (NSInteger)refusedExitCode;
- (void)setRefusedVersion:(NSString *)version exitCode:(NSInteger)exitCode;
@end

@interface GPUpdater ()
- (void)_performCheckInBackground;
- (void)_scheduledCheckFired:(NSTimer *)timer;
- (void)_deliverBackgroundPayload:(NSDictionary *)payload;
- (GPUpdateAsset *)_preferredAssetForRelease:(GPUpdateRelease *)release;
@end

static id GPDictionaryValue(id value) {
  return [value isKindOfClass:[NSDictionary class]] ? value : nil;
}

static id GPArrayValue(id value) {
  return [value isKindOfClass:[NSArray class]] ? value : nil;
}

static NSString *GPStringValue(id value) {
  return [value isKindOfClass:[NSString class]] ? value : nil;
}

static NSNumber *GPNumberValue(id value) {
  return [value isKindOfClass:[NSNumber class]] ? value : nil;
}

static NSURL *GPURLFromString(id value) {
  NSString *stringValue = GPStringValue(value);
  if (stringValue == nil || [stringValue length] == 0) {
    return nil;
  }

  return [NSURL URLWithString:stringValue];
}

static NSError *GPMakeUpdaterError(NSInteger code, NSString *description) {
  NSDictionary *userInfo = [NSDictionary dictionaryWithObject:description forKey:NSLocalizedDescriptionKey];
  return [NSError errorWithDomain:GPUpdaterErrorDomain code:code userInfo:userInfo];
}

static NSArray *GPSplitBaseVersion(NSString *version) {
  NSString *normalized = version != nil ? version : @"";
  NSRange plusRange = [normalized rangeOfString:@"+"];
  if (plusRange.location != NSNotFound) {
    normalized = [normalized substringToIndex:plusRange.location];
  }

  NSRange dashRange = [normalized rangeOfString:@"-"];
  NSString *baseVersion = dashRange.location == NSNotFound ? normalized : [normalized substringToIndex:dashRange.location];
  return [baseVersion componentsSeparatedByString:@"."];
}

static NSArray *GPSplitPreRelease(NSString *version) {
  NSString *normalized = version != nil ? version : @"";
  NSRange plusRange = [normalized rangeOfString:@"+"];
  if (plusRange.location != NSNotFound) {
    normalized = [normalized substringToIndex:plusRange.location];
  }

  NSRange dashRange = [normalized rangeOfString:@"-"];
  if (dashRange.location == NSNotFound) {
    return [NSArray array];
  }

  NSString *suffix = [normalized substringFromIndex:(dashRange.location + 1)];
  if ([suffix length] == 0) {
    return [NSArray array];
  }

  return [suffix componentsSeparatedByString:@"."];
}

static BOOL GPStringIsDigitsOnly(NSString *value) {
  if (value == nil || [value length] == 0) {
    return NO;
  }

  NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
  return [value rangeOfCharacterFromSet:nonDigits].location == NSNotFound;
}

static NSComparisonResult GPCompareVersionIdentifier(NSString *left, NSString *right) {
  BOOL leftNumeric = GPStringIsDigitsOnly(left);
  BOOL rightNumeric = GPStringIsDigitsOnly(right);

  if (leftNumeric && rightNumeric) {
    long long leftValue = [left longLongValue];
    long long rightValue = [right longLongValue];
    if (leftValue < rightValue) {
      return NSOrderedAscending;
    }
    if (leftValue > rightValue) {
      return NSOrderedDescending;
    }
    return NSOrderedSame;
  }

  if (leftNumeric && !rightNumeric) {
    return NSOrderedAscending;
  }

  if (!leftNumeric && rightNumeric) {
    return NSOrderedDescending;
  }

  return [left compare:right options:NSCaseInsensitiveSearch];
}

static NSComparisonResult GPCompareVersions(NSString *leftVersion, NSString *rightVersion) {
  NSArray *leftBase = GPSplitBaseVersion(leftVersion);
  NSArray *rightBase = GPSplitBaseVersion(rightVersion);
  NSUInteger maxBaseCount = MAX([leftBase count], [rightBase count]);
  NSUInteger index = 0;

  for (index = 0; index < maxBaseCount; index++) {
    long long leftValue = index < [leftBase count] ? [[leftBase objectAtIndex:index] longLongValue] : 0;
    long long rightValue = index < [rightBase count] ? [[rightBase objectAtIndex:index] longLongValue] : 0;
    if (leftValue < rightValue) {
      return NSOrderedAscending;
    }
    if (leftValue > rightValue) {
      return NSOrderedDescending;
    }
  }

  NSArray *leftPre = GPSplitPreRelease(leftVersion);
  NSArray *rightPre = GPSplitPreRelease(rightVersion);
  if ([leftPre count] == 0 && [rightPre count] == 0) {
    return NSOrderedSame;
  }
  if ([leftPre count] == 0) {
    return NSOrderedDescending;
  }
  if ([rightPre count] == 0) {
    return NSOrderedAscending;
  }

  NSUInteger maxPreCount = MAX([leftPre count], [rightPre count]);
  for (index = 0; index < maxPreCount; index++) {
    if (index >= [leftPre count]) {
      return NSOrderedAscending;
    }
    if (index >= [rightPre count]) {
      return NSOrderedDescending;
    }

    NSComparisonResult comparison = GPCompareVersionIdentifier([leftPre objectAtIndex:index], [rightPre objectAtIndex:index]);
    if (comparison != NSOrderedSame) {
      return comparison;
    }
  }

  return NSOrderedSame;
}

NSString *GPUpdaterCurrentPlatform(void) {
#if defined(__APPLE__)
  return @"macos";
#else
#if defined(_WIN32)
  NSString *system = @"windows";
#else
  NSString *system = @"linux";
#endif
#if defined(__x86_64__) || defined(_M_X64)
  NSString *architecture = @"x64";
#elif defined(__aarch64__) || defined(_M_ARM64)
  NSString *architecture = @"arm64";
#else
  NSString *architecture = @"unknown";
#endif
  return [NSString stringWithFormat:@"%@-%@", system, architecture];
#endif
}

GPUpdateAsset *GPUpdaterPreferredAsset(NSArray *assets, NSString *backend, NSString *platform) {
  BOOL x64 = [platform hasSuffix:@"-x64"];
  NSEnumerator *assetEnumerator = [assets objectEnumerator];
  GPUpdateAsset *asset = nil;
  while ((asset = [assetEnumerator nextObject]) != nil) {
    if (![[asset backend] isEqualToString:backend]) {
      continue;
    }
    if ([[asset platform] length] == 0 ? x64 : [[asset platform] isEqualToString:platform]) {
      return asset;
    }
  }
  return nil;
}

BOOL GPUpdaterIsPlainFileName(NSString *name) {
  NSUInteger length = [name length];
  if (length == 0 || [name isEqualToString:@"."] || [name isEqualToString:@".."]) {
    return NO;
  }

  NSUInteger index = 0;
  for (index = 0; index < length; index++) {
    unichar character = [name characterAtIndex:index];
    if (character < 0x20 || (character >= 0x7f && character < 0xa0)) {
      return NO;
    }
    if (character < 0x80 && strchr("/\\:*?\"<>|", (int)character) != NULL) {
      return NO;
    }
  }

  // Windows drops trailing dots and spaces.
  unichar last = [name characterAtIndex:length - 1];
  if (last == '.' || last == ' ') {
    return NO;
  }

  // Windows device names are reserved with any extension ("nul.msi").
  NSString *stem = [[name componentsSeparatedByString:@"."] objectAtIndex:0];
  stem = [[stem stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" "]] uppercaseString];
  if ([[NSArray arrayWithObjects:@"CON", @"PRN", @"AUX", @"NUL", @"CONIN$", @"CONOUT$", nil] containsObject:stem]) {
    return NO;
  }
  if ([stem length] == 4 && ([stem hasPrefix:@"COM"] || [stem hasPrefix:@"LPT"])) {
    // The superscript digits 1, 2 and 3 count as digits here.
    unichar digit = [stem characterAtIndex:3];
    if ((digit >= '0' && digit <= '9') || digit == 0xb9 || digit == 0xb2 || digit == 0xb3) {
      return NO;
    }
  }
  return YES;
}

NSComparisonResult GPUpdaterCompareVersions(NSString *leftVersion, NSString *rightVersion) {
  return GPCompareVersions(leftVersion, rightVersion);
}

NSData *GPUpdaterVersionSignatureMessage(NSString *packageIdentifier, NSString *version, NSString *channel, NSString *platform, NSString *SHA256) {
  NSArray *parts = [NSArray arrayWithObjects:@"gnustep-packager-update-v1",
                                             packageIdentifier ? packageIdentifier : @"",
                                             version ? version : @"",
                                             channel ? channel : @"",
                                             platform ? platform : @"",
                                             SHA256 ? [SHA256 lowercaseString] : @"",
                                             nil];
  NSCharacterSet *lineBreaks = [NSCharacterSet newlineCharacterSet];
  NSUInteger index = 0;
  for (index = 0; index < [parts count]; index++) {
    NSString *part = [parts objectAtIndex:index];
    if ([part length] == 0 || [part rangeOfCharacterFromSet:lineBreaks].location != NSNotFound) {
      return nil;
    }
  }
  return [[parts componentsJoinedByString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
}

static GPUpdateAsset *GPUpdateAssetFromDictionary(NSDictionary *dictionary) {
  if (dictionary == nil) {
    return nil;
  }

  GPUpdateAsset *asset = [[[GPUpdateAsset alloc] init] autorelease];
  asset.backend = GPStringValue([dictionary objectForKey:@"backend"]);
  asset.platform = GPStringValue([dictionary objectForKey:@"platform"]);
  asset.kind = GPStringValue([dictionary objectForKey:@"kind"]);
  asset.name = GPStringValue([dictionary objectForKey:@"name"]);
  asset.URL = GPURLFromString([dictionary objectForKey:@"url"]);
  asset.SHA256 = GPStringValue([dictionary objectForKey:@"sha256"]);
  asset.installScope = GPStringValue([dictionary objectForKey:@"installScope"]);
  asset.installerVersion = GPStringValue([dictionary objectForKey:@"msiVersion"]);
  asset.updateInformation = GPStringValue([dictionary objectForKey:@"updateInformation"]);
  asset.edSignature = GPStringValue([dictionary objectForKey:@"edSignature"]);
  asset.versionSignature = GPStringValue([dictionary objectForKey:@"versionSignature"]);

  NSNumber *sizeValue = GPNumberValue([dictionary objectForKey:@"sizeBytes"]);
  asset.sizeBytes = sizeValue != nil ? [sizeValue unsignedLongLongValue] : 0ULL;

  NSDictionary *zsync = GPDictionaryValue([dictionary objectForKey:@"zsync"]);
  if (zsync != nil) {
    asset.zsyncURL = GPURLFromString([zsync objectForKey:@"url"]);
  }

  if ([asset.backend length] == 0 || !GPUpdaterIsPlainFileName(asset.name) || asset.URL == nil) {
    return nil;
  }
  // "kind" may be left out or empty, but one that isn't a string is a broken entry.
  if ([dictionary objectForKey:@"kind"] != nil && asset.kind == nil) {
    return nil;
  }

  return asset;
}

static GPUpdateRelease *GPUpdateReleaseFromDictionary(NSDictionary *dictionary) {
  if (dictionary == nil) {
    return nil;
  }

  NSMutableArray *assets = [NSMutableArray array];
  NSArray *assetDictionaries = GPArrayValue([dictionary objectForKey:@"assets"]);
  NSEnumerator *assetEnumerator = [assetDictionaries objectEnumerator];
  NSDictionary *assetDictionary = nil;
  while ((assetDictionary = [assetEnumerator nextObject]) != nil) {
    GPUpdateAsset *asset = GPUpdateAssetFromDictionary(GPDictionaryValue(assetDictionary));
    if (asset != nil) {
      [assets addObject:asset];
    }
  }

  GPUpdateRelease *release = [[[GPUpdateRelease alloc] init] autorelease];
  release.version = GPStringValue([dictionary objectForKey:@"version"]);
  release.tag = GPStringValue([dictionary objectForKey:@"tag"]);
  release.releaseNotesURL = GPURLFromString([dictionary objectForKey:@"releaseNotesUrl"]);
  release.assets = [NSArray arrayWithArray:assets];

  if ([release.version length] == 0 || [[release assets] count] == 0) {
    return nil;
  }

  return release;
}

GPUpdateRelease *GPUpdaterReleaseFromDictionary(NSDictionary *dictionary) {
  return GPUpdateReleaseFromDictionary([dictionary isKindOfClass:[NSDictionary class]] ? dictionary : nil);
}

@implementation GPUpdateAsset

@synthesize backend = _backend;
@synthesize platform = _platform;
@synthesize kind = _kind;
@synthesize name = _name;
@synthesize URL = _URL;
@synthesize SHA256 = _SHA256;
@synthesize sizeBytes = _sizeBytes;
@synthesize installScope = _installScope;
@synthesize installerVersion = _installerVersion;
@synthesize updateInformation = _updateInformation;
@synthesize zsyncURL = _zsyncURL;
@synthesize edSignature = _edSignature;
@synthesize versionSignature = _versionSignature;

- (void)dealloc {
  [_backend release];
  [_platform release];
  [_kind release];
  [_name release];
  [_URL release];
  [_SHA256 release];
  [_installScope release];
  [_installerVersion release];
  [_updateInformation release];
  [_zsyncURL release];
  [_edSignature release];
  [_versionSignature release];
  [super dealloc];
}

@end

@implementation GPUpdateRelease

@synthesize version = _version;
@synthesize tag = _tag;
@synthesize releaseNotesURL = _releaseNotesURL;
@synthesize assets = _assets;

- (void)dealloc {
  [_version release];
  [_tag release];
  [_releaseNotesURL release];
  [_assets release];
  [super dealloc];
}

@end

@implementation GPUpdateCheckResult

@synthesize status = _status;
@synthesize currentVersion = _currentVersion;
@synthesize latestVersion = _latestVersion;
@synthesize release = _release;
@synthesize asset = _asset;

- (BOOL)hasUpdate {
  return self.status == GPUpdateCheckStatusUpdateAvailable;
}

- (void)dealloc {
  [_currentVersion release];
  [_latestVersion release];
  [_release release];
  [_asset release];
  [super dealloc];
}

@end

// Whether a feed override may be used: https anywhere, http only to this
// machine (a feed served locally for a test), or a file. Anything else is
// ignored, so the knob can't point an installed app at an unprotected feed
// elsewhere.
static BOOL GPFeedOverrideURLAllowed(NSURL *url) {
  NSString *scheme = [[url scheme] lowercaseString];
  NSString *host = [[url host] lowercaseString];
  if ([scheme isEqualToString:@"https"]) {
    return [host length] > 0;
  }
  if ([scheme isEqualToString:@"http"]) {
    return [host isEqualToString:@"localhost"] || [host isEqualToString:@"127.0.0.1"] ||
      [host isEqualToString:@"::1"] || [host isEqualToString:@"[::1]"];
  }
  return [scheme isEqualToString:@"file"];
}

// A feed other than the packaged one, for testing an update without
// touching the published feed: the GP_UPDATER_FEED_URL environment
// variable, or else the GPUpdaterFeedURL user default. Only for testing:
// its use is logged, and it is ignored unless GPFeedOverrideURLAllowed.
// Signature checks still apply when the configuration has a public key.
static void GPApplyFeedOverride(GPUpdaterConfiguration *configuration) {
  if (configuration == nil) {
    return;
  }
  NSString *source = @"GP_UPDATER_FEED_URL";
  NSString *value = [[[NSProcessInfo processInfo] environment] objectForKey:source];
  if ([value length] == 0) {
    source = @"GPUpdaterFeedURL";
    value = GPStringValue([[NSUserDefaults standardUserDefaults] objectForKey:source]);
  }
  if ([value length] == 0) {
    return;
  }
  NSURL *url = GPURLFromString(value);
  if (url == nil || !GPFeedOverrideURLAllowed(url)) {
    NSLog(@"GPUpdater: ignoring the test feed in %@ '%@': it must be https, http to localhost or 127.0.0.1, or a file URL.", source, value);
    return;
  }
  NSLog(@"GPUpdater: TESTING: the update feed is overridden by %@: %@ (packaged feed: %@)", source, [url absoluteString], [configuration.feedURL absoluteString]);
  configuration.feedURL = url;
}

@implementation GPUpdaterConfiguration

@synthesize packageIdentifier = _packageIdentifier;
@synthesize packageName = _packageName;
@synthesize displayName = _displayName;
@synthesize currentVersion = _currentVersion;
@synthesize backend = _backend;
@synthesize channel = _channel;
@synthesize feedURL = _feedURL;
@synthesize minimumCheckInterval = _minimumCheckInterval;
@synthesize startupDelay = _startupDelay;
@synthesize publicEDKey = _publicEDKey;
@synthesize launcherRelativePath = _launcherRelativePath;
@synthesize relaunchExecutablePath = _relaunchExecutablePath;

+ (instancetype)configurationWithContentsOfFile:(NSString *)path error:(NSError **)error {
  NSData *data = [NSData dataWithContentsOfFile:path];
  if (data == nil) {
    if (error != NULL) {
      *error = GPMakeUpdaterError(GPUpdaterErrorConfigurationNotFound, @"Updater runtime configuration file was not found.");
    }
    return nil;
  }

  NSError *jsonError = nil;
  id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
  if (object == nil || ![object isKindOfClass:[NSDictionary class]]) {
    if (error != NULL) {
      *error = jsonError != nil ? jsonError : GPMakeUpdaterError(GPUpdaterErrorFeedParseFailed, @"Updater runtime configuration could not be parsed as JSON.");
    }
    return nil;
  }

  return [self configurationWithDictionary:(NSDictionary *)object error:error];
}

+ (instancetype)configurationWithDictionary:(NSDictionary *)dictionary error:(NSError **)error {
  NSDictionary *package = GPDictionaryValue([dictionary objectForKey:@"package"]);
  NSDictionary *updates = GPDictionaryValue([dictionary objectForKey:@"updates"]);
  if (package == nil || updates == nil) {
    if (error != NULL) {
      *error = GPMakeUpdaterError(GPUpdaterErrorInvalidConfiguration, @"Updater runtime configuration must contain 'package' and 'updates' objects.");
    }
    return nil;
  }

  NSString *packageIdentifier = GPStringValue([package objectForKey:@"id"]);
  NSString *packageName = GPStringValue([package objectForKey:@"name"]);
  NSString *displayName = GPStringValue([package objectForKey:@"displayName"]);
  NSString *currentVersion = GPStringValue([package objectForKey:@"version"]);
  NSString *backend = GPStringValue([package objectForKey:@"backend"]);
  NSString *channel = GPStringValue([updates objectForKey:@"channel"]);
  NSURL *feedURL = GPURLFromString([updates objectForKey:@"feedUrl"]);
  NSNumber *minimumHours = GPNumberValue([updates objectForKey:@"minimumCheckIntervalHours"]);
  NSNumber *startupDelay = GPNumberValue([updates objectForKey:@"startupDelaySeconds"]);

  if ([packageIdentifier length] == 0 || [packageName length] == 0 || [currentVersion length] == 0 || [backend length] == 0 || feedURL == nil) {
    if (error != NULL) {
      *error = GPMakeUpdaterError(GPUpdaterErrorInvalidConfiguration, @"Updater runtime configuration is missing required package identity, backend, or feed URL values.");
    }
    return nil;
  }

  GPUpdaterConfiguration *configuration = [[[GPUpdaterConfiguration alloc] init] autorelease];
  configuration.packageIdentifier = packageIdentifier;
  configuration.packageName = packageName;
  configuration.displayName = [displayName length] > 0 ? displayName : packageName;
  configuration.currentVersion = currentVersion;
  configuration.backend = backend;
  configuration.channel = [channel length] > 0 ? channel : @"stable";
  configuration.feedURL = feedURL;
  configuration.minimumCheckInterval = (minimumHours != nil ? [minimumHours doubleValue] : 24.0) * 3600.0;
  configuration.startupDelay = startupDelay != nil ? [startupDelay doubleValue] : 15.0;
  NSString *publicEDKey = GPStringValue([updates objectForKey:@"publicEDKey"]);
  configuration.publicEDKey = [publicEDKey length] > 0 ? publicEDKey : nil;
  NSString *launcherRelativePath = GPStringValue([package objectForKey:@"launcherRelativePath"]);
  configuration.launcherRelativePath = [launcherRelativePath length] > 0 ? launcherRelativePath : nil;
  return configuration;
}

+ (instancetype)packagedConfigurationWithError:(NSError **)error {
  // Inside a Flatpak the app's files are Flatpak's to update, through the
  // remote it was installed from; the updater stays off even if a packaged
  // configuration was shipped by mistake.
  NSDictionary *environment = [[NSProcessInfo processInfo] environment];
  if ([[environment objectForKey:@"FLATPAK_ID"] length] > 0 ||
      [[NSFileManager defaultManager] fileExistsAtPath:@"/.flatpak-info"]) {
    if (error != NULL) {
      *error = GPMakeUpdaterError(GPUpdaterErrorConfigurationNotFound, @"Updates for this copy come through Flatpak.");
    }
    return nil;
  }

  NSBundle *mainBundle = [NSBundle mainBundle];
  NSString *executablePath = [mainBundle executablePath];
  if ([executablePath length] == 0) {
    NSArray *arguments = [[NSProcessInfo processInfo] arguments];
    executablePath = [arguments count] > 0 ? [arguments objectAtIndex:0] : nil;
  }

  if ([executablePath length] == 0) {
    if (error != NULL) {
      *error = GPMakeUpdaterError(GPUpdaterErrorConfigurationNotFound, @"The packaged updater configuration could not be located because the main executable path is unknown.");
    }
    return nil;
  }

  // Each candidate with the folder it is relative to: the install root.
  NSMutableArray *candidatePaths = [NSMutableArray array];
  NSMutableArray *candidateRoots = [NSMutableArray array];
  NSString *currentDirectory = [executablePath stringByDeletingLastPathComponent];
  NSUInteger depth = 0;
  while ([currentDirectory length] > 1 && depth < 8) {
    [candidatePaths addObject:[currentDirectory stringByAppendingPathComponent:GPUpdaterRuntimeConfigRelativePath]];
    [candidateRoots addObject:currentDirectory];
    [candidatePaths addObject:[currentDirectory stringByAppendingPathComponent:GPUpdaterAppImageRuntimeConfigRelativePath]];
    [candidateRoots addObject:currentDirectory];

    NSString *parentDirectory = [currentDirectory stringByDeletingLastPathComponent];
    if ([parentDirectory isEqualToString:currentDirectory]) {
      break;
    }

    currentDirectory = parentDirectory;
    depth++;
  }

  NSUInteger index;
  for (index = 0; index < [candidatePaths count]; index++) {
    NSString *candidatePath = [candidatePaths objectAtIndex:index];
    if ([[NSFileManager defaultManager] fileExistsAtPath:candidatePath]) {
      GPUpdaterConfiguration *configuration = [self configurationWithContentsOfFile:candidatePath error:error];
      GPApplyFeedOverride(configuration);
      // The package's launcher (the MSI's root executable), which sets up
      // the environment the app runs in: relaunched after an install.
      if (configuration.launcherRelativePath != nil) {
        NSString *launcherPath = [[candidateRoots objectAtIndex:index]
          stringByAppendingPathComponent:configuration.launcherRelativePath];
        if ([[NSFileManager defaultManager] fileExistsAtPath:launcherPath]) {
          configuration.relaunchExecutablePath = launcherPath;
        }
      }
      return configuration;
    }
  }

  if (error != NULL) {
    *error = GPMakeUpdaterError(GPUpdaterErrorConfigurationNotFound, @"No packaged updater configuration was found near the current executable.");
  }
  return nil;
}

- (void)dealloc {
  [_packageIdentifier release];
  [_packageName release];
  [_displayName release];
  [_currentVersion release];
  [_backend release];
  [_channel release];
  [_feedURL release];
  [_publicEDKey release];
  [_launcherRelativePath release];
  [_relaunchExecutablePath release];
  [super dealloc];
}

@end

@implementation GPUpdaterDefaultsStore

- (instancetype)initWithPackageIdentifier:(NSString *)packageIdentifier {
  self = [super init];
  if (self != nil) {
    _defaults = [[NSUserDefaults standardUserDefaults] retain];
    _prefix = [[NSString alloc] initWithFormat:@"GPUpdater.%@.", packageIdentifier];
  }
  return self;
}

- (NSString *)_key:(NSString *)suffix {
  return [NSString stringWithFormat:@"%@%@", _prefix, suffix];
}

// Seconds since 1970, not an NSDate: gnustep-base reads a plist date back shifted by the zone's
// offset, so one stored as a date moved on every read and write of the defaults. The old
// "lastCheckDate" key can't be trusted, so it's ignored, which makes one check due, and goes with
// the next time stored.
- (NSDate *)lastCheckDate {
  id time = [_defaults objectForKey:[self _key:@"lastCheckTime"]];
  if (![time isKindOfClass:[NSNumber class]]) {
    return nil;
  }
  return [NSDate dateWithTimeIntervalSince1970:[time doubleValue]];
}

- (void)setLastCheckDate:(NSDate *)date {
  [_defaults removeObjectForKey:[self _key:@"lastCheckDate"]];
  if (date != nil) {
    [_defaults setObject:[NSNumber numberWithDouble:[date timeIntervalSince1970]]
                  forKey:[self _key:@"lastCheckTime"]];
  } else {
    [_defaults removeObjectForKey:[self _key:@"lastCheckTime"]];
  }
}

- (BOOL)automaticallyChecksForUpdates {
  NSString *configuredKey = [self _key:@"automaticChecksConfigured"];
  if (![_defaults boolForKey:configuredKey]) {
    return YES;
  }

  return [_defaults boolForKey:[self _key:@"automaticChecksEnabled"]];
}

- (void)setAutomaticallyChecksForUpdates:(BOOL)enabled {
  [_defaults setBool:YES forKey:[self _key:@"automaticChecksConfigured"]];
  [_defaults setBool:enabled forKey:[self _key:@"automaticChecksEnabled"]];
  [_defaults synchronize];
}

- (NSString *)skippedVersion {
  return [_defaults stringForKey:[self _key:@"skippedVersion"]];
}

- (void)setSkippedVersion:(NSString *)version {
  if ([version length] > 0) {
    [_defaults setObject:version forKey:[self _key:@"skippedVersion"]];
  } else {
    [_defaults removeObjectForKey:[self _key:@"skippedVersion"]];
  }
  // Written now: GNUstep otherwise flushes defaults on a timer and at a
  // normal -terminate:, so a skip made just before the app was closed some
  // other way (killed, logged off) was lost.
  [_defaults synchronize];
}

- (NSString *)refusedVersion {
  return [_defaults stringForKey:[self _key:@"refusedVersion"]];
}

- (NSInteger)refusedExitCode {
  return [_defaults integerForKey:[self _key:@"refusedExitCode"]];
}

- (void)setRefusedVersion:(NSString *)version exitCode:(NSInteger)exitCode {
  if ([version length] > 0) {
    [_defaults setObject:version forKey:[self _key:@"refusedVersion"]];
    [_defaults setInteger:exitCode forKey:[self _key:@"refusedExitCode"]];
  } else {
    [_defaults removeObjectForKey:[self _key:@"refusedVersion"]];
    [_defaults removeObjectForKey:[self _key:@"refusedExitCode"]];
  }
  [_defaults synchronize];
}

- (void)dealloc {
  [_defaults release];
  [_prefix release];
  [super dealloc];
}

@end

@implementation GPUpdater {
  GPUpdaterDefaultsStore *_store;
  NSTimer *_startupTimer;
  BOOL _checkInProgress;
}

@synthesize delegate = _delegate;
@synthesize configuration = _configuration;

- (instancetype)initWithConfiguration:(GPUpdaterConfiguration *)configuration {
  self = [super init];
  if (self != nil) {
    _configuration = [configuration retain];
    _store = [[GPUpdaterDefaultsStore alloc] initWithPackageIdentifier:[configuration packageIdentifier]];
    _startupTimer = nil;
    _checkInProgress = NO;
  }
  return self;
}

- (NSDate *)lastCheckDate {
  return [_store lastCheckDate];
}

- (BOOL)automaticallyChecksForUpdates {
  return [_store automaticallyChecksForUpdates];
}

- (void)setAutomaticallyChecksForUpdates:(BOOL)enabled {
  [_store setAutomaticallyChecksForUpdates:enabled];
}

- (NSString *)skippedVersion {
  return [_store skippedVersion];
}

- (void)skipVersion:(NSString *)version {
  [_store setSkippedVersion:version];
}

- (void)clearSkippedVersion {
  [_store setSkippedVersion:nil];
}

- (void)recordFailedInstall:(GPUpdaterApplyOutcome *)outcome {
  NSString *version = [outcome version];
  if ([version length] == 0) {
    return;
  }
  if ([outcome refusedByPolicy]) {
    [_store setRefusedVersion:version exitCode:[outcome installerExitCode]];
  } else if ([version isEqualToString:[_store refusedVersion]]) {
    [_store setRefusedVersion:nil exitCode:0];
  }
}

- (NSString *)policyRefusalForVersion:(NSString *)version {
  if ([version length] == 0 || ![version isEqualToString:[_store refusedVersion]]) {
    return nil;
  }
  return GPUpdaterDescribeMSIExitCode([_store refusedExitCode]);
}

- (BOOL)shouldCheckNow {
  if (![self automaticallyChecksForUpdates]) {
    return NO;
  }

  NSDate *lastCheckDate = [self lastCheckDate];
  if (lastCheckDate == nil) {
    return YES;
  }

  NSTimeInterval elapsed = [[NSDate date] timeIntervalSinceDate:lastCheckDate];
  // A time in the future (the clock was changed) would otherwise hold checks off until it passes.
  return elapsed < 0 || elapsed >= [[self configuration] minimumCheckInterval];
}

- (void)start {
  if (![self shouldCheckNow]) {
    return;
  }

  [_startupTimer invalidate];
  [_startupTimer release];
  _startupTimer = [[NSTimer scheduledTimerWithTimeInterval:[[self configuration] startupDelay]
                                                    target:self
                                                  selector:@selector(_scheduledCheckFired:)
                                                  userInfo:nil
                                                   repeats:NO] retain];
}

- (void)_scheduledCheckFired:(NSTimer *)timer {
  (void)timer;
  [self checkForUpdates];
}

- (void)checkForUpdates {
  // This check replaces the one start scheduled. Left pending, that timer can't fire during the modal
  // alert this check may show (it runs in the default mode only), so it fired when Install Update
  // closed the alert, and offered the same update again over the download.
  [_startupTimer invalidate];
  [_startupTimer release];
  _startupTimer = nil;

  @synchronized (self) {
    if (_checkInProgress) {
      return;
    }
    _checkInProgress = YES;
  }

  [NSThread detachNewThreadSelector:@selector(_performCheckInBackground) toTarget:self withObject:nil];
}

- (void)_performCheckInBackground {
  NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
  NSError *error = nil;
  GPUpdateCheckResult *result = [self checkForUpdatesSynchronously:&error];

  NSMutableDictionary *payload = [NSMutableDictionary dictionary];
  if (result != nil) {
    [payload setObject:result forKey:@"result"];
  }
  if (error != nil) {
    [payload setObject:error forKey:@"error"];
  }

  [self performSelectorOnMainThread:@selector(_deliverBackgroundPayload:) withObject:payload waitUntilDone:NO];
  [pool release];
}

- (void)_deliverBackgroundPayload:(NSDictionary *)payload {
  @synchronized (self) {
    _checkInProgress = NO;
  }

  NSError *error = [payload objectForKey:@"error"];
  GPUpdateCheckResult *result = [payload objectForKey:@"result"];
  if (error != nil && [_delegate respondsToSelector:@selector(updater:didFailUpdateCheckWithError:)]) {
    [_delegate updater:self didFailUpdateCheckWithError:error];
    return;
  }

  if (result != nil && [_delegate respondsToSelector:@selector(updater:didFinishUpdateCheck:)]) {
    [_delegate updater:self didFinishUpdateCheck:result];
  }
}

- (GPUpdateAsset *)_preferredAssetForRelease:(GPUpdateRelease *)release {
  return GPUpdaterPreferredAsset([release assets], [[self configuration] backend], GPUpdaterCurrentPlatform());
}

- (GPUpdateCheckResult *)checkForUpdatesSynchronously:(NSError **)error {
  NSError *downloadError = nil;
  NSData *feedData = GPUpdaterDownloadData([[self configuration] feedURL], &downloadError);
  if (feedData == nil) {
    if (error != NULL) {
      NSString *reason = [downloadError localizedDescription];
      *error = GPMakeUpdaterError(GPUpdaterErrorFeedLoadFailed, [reason length] > 0
        ? [NSString stringWithFormat:@"The update feed could not be loaded from the configured URL: %@", reason]
        : @"The update feed could not be loaded from the configured URL.");
    }
    return nil;
  }

  NSError *jsonError = nil;
  id object = [NSJSONSerialization JSONObjectWithData:feedData options:0 error:&jsonError];
  if (object == nil || ![object isKindOfClass:[NSDictionary class]]) {
    if (error != NULL) {
      *error = jsonError != nil ? jsonError : GPMakeUpdaterError(GPUpdaterErrorFeedParseFailed, @"The update feed could not be parsed as JSON.");
    }
    return nil;
  }

  NSDictionary *feed = (NSDictionary *)object;
  NSString *feedChannel = GPStringValue([feed objectForKey:@"channel"]);
  if ([feedChannel length] > 0 && ![feedChannel isEqualToString:[[self configuration] channel]]) {
    GPUpdateCheckResult *result = [[[GPUpdateCheckResult alloc] init] autorelease];
    result.status = GPUpdateCheckStatusUpToDate;
    result.currentVersion = [[self configuration] currentVersion];
    result.latestVersion = [[self configuration] currentVersion];
    [_store setLastCheckDate:[NSDate date]];
    return result;
  }

  NSArray *releaseDictionaries = GPArrayValue([feed objectForKey:@"releases"]);
  GPUpdateRelease *bestRelease = nil;
  GPUpdateAsset *bestAsset = nil;
  // The newest release that has this backend only for other platforms.
  GPUpdateRelease *otherPlatformRelease = nil;
  NSEnumerator *releaseEnumerator = [releaseDictionaries objectEnumerator];
  NSDictionary *releaseDictionary = nil;
  while ((releaseDictionary = [releaseEnumerator nextObject]) != nil) {
    GPUpdateRelease *release = GPUpdateReleaseFromDictionary(GPDictionaryValue(releaseDictionary));
    if (release == nil) {
      continue;
    }

    GPUpdateAsset *asset = [self _preferredAssetForRelease:release];
    if (asset == nil) {
      BOOL hasBackend = NO;
      NSEnumerator *assetEnumerator = [[release assets] objectEnumerator];
      GPUpdateAsset *candidate = nil;
      while ((candidate = [assetEnumerator nextObject]) != nil) {
        if ([[candidate backend] isEqualToString:[[self configuration] backend]]) {
          hasBackend = YES;
        }
      }
      if (hasBackend &&
          GPCompareVersions([release version], [[self configuration] currentVersion]) == NSOrderedDescending &&
          (otherPlatformRelease == nil || GPCompareVersions([release version], [otherPlatformRelease version]) == NSOrderedDescending)) {
        otherPlatformRelease = release;
      }
      continue;
    }

    if (GPCompareVersions([release version], [[self configuration] currentVersion]) != NSOrderedDescending) {
      continue;
    }

    if (bestRelease == nil || GPCompareVersions([release version], [bestRelease version]) == NSOrderedDescending) {
      bestRelease = release;
      bestAsset = asset;
    }
  }

  [_store setLastCheckDate:[NSDate date]];

  GPUpdateCheckResult *result = [[[GPUpdateCheckResult alloc] init] autorelease];
  result.currentVersion = [[self configuration] currentVersion];

  if ((bestRelease == nil || bestAsset == nil) && otherPlatformRelease != nil) {
    // A newer version exists, but not for this computer: say so rather than
    // report the app as up to date or install another platform's build.
    if (error != NULL) {
      *error = GPMakeUpdaterError(GPUpdaterErrorNoAssetForPlatform,
        [NSString stringWithFormat:@"Version %@ is available, but has no download for this computer (%@).",
          [otherPlatformRelease version], GPUpdaterCurrentPlatform()]);
    }
    return nil;
  }

  if (bestRelease == nil || bestAsset == nil) {
    result.status = GPUpdateCheckStatusUpToDate;
    result.latestVersion = [[self configuration] currentVersion];
    return result;
  }

  result.latestVersion = [bestRelease version];
  result.release = bestRelease;
  result.asset = bestAsset;

  if ([[self skippedVersion] isEqualToString:[bestRelease version]]) {
    result.status = GPUpdateCheckStatusSkipped;
  } else {
    result.status = GPUpdateCheckStatusUpdateAvailable;
  }

  return result;
}

- (void)dealloc {
  [_configuration release];
  [_store release];
  [_startupTimer invalidate];
  [_startupTimer release];
  [super dealloc];
}

@end
