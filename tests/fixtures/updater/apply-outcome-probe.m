// Drives GPUpdaterApplyOutcome for tests/shared/UpdaterHelperRuntime.Tests.ps1:
//   apply-outcome-probe record <directory> <version> <backend> <url>
//   apply-outcome-probe outcome <directory>    (prints JSON, or null)
//   apply-outcome-probe remove-downloads <directory>
//   apply-outcome-probe clear <directory>
//   apply-outcome-probe owner                  (prints JSON for this process, then waits for stdin to close)
//   apply-outcome-probe owned <directory>      (prints true or false)
//   apply-outcome-probe write-plan <directory>
//   apply-outcome-probe launch <directory>     (prints failed or none)
//   apply-outcome-probe launch-paused <directory>
//     (the same, but prints "clearing" and waits for a line on stdin just
//     before it clears the directory)
//   apply-outcome-probe describe <msiexec exit code>
//   apply-outcome-probe update <directory> <helper> <plan template>
//     (one window of an app: prepares the plan's update with the helper, says
//     "ready", and at the next line on stdin has the helper install it, says
//     "quit" and exits, or says why it was refused)
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "GPUpdaterApplyOutcome.h"

static void GPProbePrint(NSString *text) {
  printf("%s\n", [text UTF8String]);
}

static IMP GPProbeClearDirectory;

static void GPProbePausedClearDirectory(id self, SEL command, NSString *directory) {
  GPProbePrint(@"clearing");
  fflush(stdout);
  int character;
  while ((character = getchar()) != EOF && character != '\n') {
  }
  ((void (*)(id, SEL, NSString *))GPProbeClearDirectory)(self, command, directory);
}

// On Windows argv is in the ANSI code page; GNUstep's copy is not.
static NSString *GPProbeArgument(const char *argv[], int index) {
#if defined(_WIN32)
  (void)argv;
  return [[[NSProcessInfo processInfo] arguments] objectAtIndex:index];
#else
  return [NSString stringWithUTF8String:argv[index]];
#endif
}

int main(int argc, const char *argv[]) {
  NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
  int status = 0;
  NSString *command = argc > 1 ? GPProbeArgument(argv, 1) : @"";
  NSString *argument = argc > 2 ? GPProbeArgument(argv, 2) : @"";

  if ([command isEqualToString:@"record"] && argc == 6) {
    BOOL recorded = [GPUpdaterApplyOutcome recordRequestInDirectory:argument
                                                            version:GPProbeArgument(argv, 3)
                                                            backend:GPProbeArgument(argv, 4)
                                                        downloadURL:[NSURL URLWithString:GPProbeArgument(argv, 5)]];
    status = recorded ? 0 : 1;
  } else if ([command isEqualToString:@"outcome"] && argc == 3) {
    GPUpdaterApplyOutcome *outcome = [GPUpdaterApplyOutcome outcomeInDirectory:argument];
    if (outcome == nil) {
      GPProbePrint(@"null");
    } else {
      NSMutableDictionary *result = [NSMutableDictionary dictionary];
      [result setObject:[outcome status] forKey:@"status"];
      [result setObject:[NSNumber numberWithBool:[outcome failed]] forKey:@"failed"];
      [result setObject:[NSNumber numberWithInteger:[outcome installerExitCode]] forKey:@"installerExitCode"];
      if ([outcome version] != nil) {
        [result setObject:[outcome version] forKey:@"version"];
      }
      if ([outcome backend] != nil) {
        [result setObject:[outcome backend] forKey:@"backend"];
      }
      if ([outcome failureReason] != nil) {
        [result setObject:[outcome failureReason] forKey:@"failureReason"];
      }
      if ([outcome downloadURL] != nil) {
        [result setObject:[[outcome downloadURL] absoluteString] forKey:@"downloadUrl"];
      }
      if ([outcome logPath] != nil) {
        [result setObject:[outcome logPath] forKey:@"logPath"];
      }
      NSData *data = [NSJSONSerialization dataWithJSONObject:result options:0 error:NULL];
      GPProbePrint([[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease]);
    }
  } else if ([command isEqualToString:@"remove-downloads"] && argc == 3) {
    [[GPUpdaterApplyOutcome outcomeInDirectory:argument] removeFinishedDownloadsInDirectory:argument];
  } else if ([command isEqualToString:@"clear"] && argc == 3) {
    [GPUpdaterApplyOutcome clearDirectory:argument];
  } else if ([command isEqualToString:@"owner"] && argc == 2) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:[GPUpdaterApplyOutcome ownerRecordForCurrentProcess] options:0 error:NULL];
    GPProbePrint([[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease]);
    fflush(stdout);
    while (getchar() != EOF) {
    }
  } else if ([command isEqualToString:@"owned"] && argc == 3) {
    GPProbePrint([GPUpdaterApplyOutcome isDirectoryOwnedByAnotherProcess:argument] ? @"true" : @"false");
  } else if ([command isEqualToString:@"write-plan"] && argc == 3) {
    NSDictionary *plan = [NSDictionary dictionaryWithObject:@"new" forKey:@"test"];
    NSError *error = nil;
    status = [GPUpdaterApplyOutcome writePlan:plan inDirectory:argument error:&error] ? 0 : 1;
    if (error != nil) {
      GPProbePrint([error localizedDescription]);
    }
  } else if (([command isEqualToString:@"launch"] || [command isEqualToString:@"launch-paused"]) && argc == 3) {
    if ([command isEqualToString:@"launch-paused"]) {
      Method method = class_getClassMethod([GPUpdaterApplyOutcome class], @selector(clearDirectory:));
      GPProbeClearDirectory = method_setImplementation(method, (IMP)GPProbePausedClearDirectory);
    }
    GPProbePrint([GPUpdaterApplyOutcome cleanUpAtLaunchInDirectory:argument] != nil ? @"failed" : @"none");
  } else if ([command isEqualToString:@"describe"] && argc == 3) {
    GPProbePrint(GPUpdaterDescribeMSIExitCode([argument integerValue]));
  } else if ([command isEqualToString:@"update"] && argc == 5) {
    NSString *helper = GPProbeArgument(argv, 3);
    NSString *planPath = [argument stringByAppendingPathComponent:@"update-plan.json"];
    NSString *statePath = [argument stringByAppendingPathComponent:@"update-state.json"];
    NSData *template = [NSData dataWithContentsOfFile:GPProbeArgument(argv, 4)];
    NSDictionary *plan = template != nil ? [NSJSONSerialization JSONObjectWithData:template options:0 error:NULL] : nil;
    if (![GPUpdaterApplyOutcome writePlan:plan inDirectory:argument error:NULL]) {
      return 3;
    }
    NSArray *files = [NSArray arrayWithObjects:@"--plan", planPath, @"--state-file", statePath, nil];
    NSTask *prepare = [NSTask launchedTaskWithLaunchPath:helper
                                               arguments:[[NSArray arrayWithObjects:@"--mode", @"prepare", nil] arrayByAddingObjectsFromArray:files]];
    [prepare waitUntilExit];
    if ([prepare terminationStatus] != 0) {
      return 4;
    }
    GPProbePrint(@"ready");
    fflush(stdout);
    if (getchar() == EOF) {
      return 5;
    }
    NSError *error = nil;
    if (![GPUpdaterApplyOutcome claimInstallInDirectory:argument
                                                version:[[plan objectForKey:@"release"] objectForKey:@"version"]
                                                backend:[[plan objectForKey:@"package"] objectForKey:@"backend"]
                                            downloadURL:nil
                                                 script:NULL
                                                  error:&error]) {
      GPProbePrint([@"refused: " stringByAppendingString:[error localizedDescription]]);
    } else {
      NSString *pid = [NSString stringWithFormat:@"%d", [[NSProcessInfo processInfo] processIdentifier]];
      [NSTask launchedTaskWithLaunchPath:helper
                               arguments:[[NSArray arrayWithObjects:@"--mode", @"apply", @"--wait-pid", pid, nil] arrayByAddingObjectsFromArray:files]];
      GPProbePrint(@"quit");
    }
  } else {
    fprintf(stderr, "usage: apply-outcome-probe record|outcome|remove-downloads|clear|owner|owned|write-plan|launch|launch-paused|describe|update ...\n");
    status = 2;
  }

  [pool release];
  return status;
}
