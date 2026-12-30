// Test-only probe: argv is deliberately recorded by the fixture, never the updater.
#define main GPHelperEntryForTest
#import "../../../updater/objc/gp-update-helper/Source/main.m"
#undef main
#import "GPUpdaterApplyOutcome.h"
int main(int argc, const char **argv) {
  NSAutoreleasePool *pool = [NSAutoreleasePool new];
  if (argc < 2) return 2;
  NSString *mode = [NSString stringWithUTF8String:argv[1]];
  if ([mode isEqual:@"invalid"]) {
    BOOL ok = !GPUpdaterCaptureLaunchArguments(0, NULL)
      && !GPUpdaterRelaunchArgumentsAreValid((id)@"bad")
      && !GPUpdaterRelaunchArgumentsAreValid(@[@1])
      && !GPUpdaterRelaunchArgumentsAreValid(@[@"nul\0inside"]);
    [pool drain]; return ok ? 0 : 3;
  }
  if ([mode isEqual:@"fallback"]) {
    if (!GPUpdaterCaptureLaunchArguments(argc - 1, argv + 1))
      fprintf(stderr, "Launch arguments could not be captured; update relaunch will use no arguments.\n");
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"execution": @{@"relaunchArguments": GPUpdaterLaunchArguments()}} options:0 error:NULL];
    fwrite([data bytes], 1, [data length], stdout);
    [pool drain]; return 0;
  }
  if ([mode isEqual:@"environment"]) {
    // What a program this app starts would inherit.
    BOOL captured = GPUpdaterCaptureLaunchArguments(argc - 1, argv + 1);
    NSTask *task = [NSTask launchedTaskWithLaunchPath:@"/bin/sh" arguments:@[@"-c", @"test -z \"${GP_LAUNCHER_ARGUMENT_COUNT+x}\""]];
    [task waitUntilExit];
    BOOL ok = captured && getenv("GP_LAUNCHER_ARGUMENT_COUNT") == NULL && [task terminationStatus] == 0;
    [pool drain]; return ok ? 0 : 3;
  }
  if ([mode isEqual:@"window"]) {
    // One window of an app: window <directory> <AppImage> <plan> <arguments...>
    // Prepares the plan's update as the UI and the helper do, says "ready",
    // and at the next line on stdin restarts to install it.
    NSString *root = [NSString stringWithUTF8String:argv[2]];
    NSString *statePath = [root stringByAppendingPathComponent:@"update-state.json"];
    NSMutableDictionary *plan = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[4]]] options:NSJSONReadingMutableContainers error:NULL];
    if (!GPUpdaterCaptureLaunchArguments(argc - 4, argv + 4)) return 2;
    [plan setObject:@{@"stateFile": statePath, @"workingRoot": root, @"relaunchArguments": GPUpdaterLaunchArguments(),
      @"linux": @{@"currentAppImagePath": [NSString stringWithUTF8String:argv[3]]}} forKey:@"execution"];
    if (![GPUpdaterApplyOutcome writePlan:plan inDirectory:root error:NULL]) return 3;
    NSDictionary *written = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"update-plan.json"]] options:0 error:NULL];
    if (GPHelperPrepare(written, statePath, NO) != 0) return 4;
    printf("ready\n"); fflush(stdout);
    if (getchar() == EOF) return 0;
    NSString *script = nil;
    NSError *error = nil;
    if (![GPUpdaterApplyOutcome claimInstallInDirectory:root version:@"1.2.3" backend:@"appimage" downloadURL:nil script:&script error:&error]) {
      printf("refused: %s\n", [[error localizedDescription] UTF8String]);
    } else {
      [NSTask launchedTaskWithLaunchPath:@"/bin/sh" arguments:@[script, [NSString stringWithFormat:@"%d", getpid()]]];
      printf("quit\n");
    }
    fflush(stdout);
    [pool drain]; return 0;
  }
  if ([mode isEqual:@"cleanup"]) {
    [GPUpdaterApplyOutcome cleanUpAtLaunchInDirectory:[NSString stringWithUTF8String:argv[2]]];
    [pool drain]; return 0;
  }
  if ([mode isEqual:@"private"]) {
    BOOL ok = GPUpdaterWritePrivateData([@"secret" dataUsingEncoding:NSUTF8StringEncoding], [NSString stringWithUTF8String:argv[2]]);
    [pool drain]; return ok ? 0 : 3;
  }
  int offset = [mode isEqual:@"script"] ? 4 : 1;
  if (argc <= offset || !GPUpdaterCaptureLaunchArguments(argc - offset, argv + offset)) return 2;
  if ([mode isEqual:@"script"]) {
    NSString *root = [NSString stringWithUTF8String:argv[2]];
    NSString *path = GPHelperWriteAppImageApplyScript(@"appimage-replace",
      [NSString stringWithUTF8String:argv[3]], [NSString stringWithUTF8String:argv[4]], nil,
      [root stringByAppendingPathComponent:@"update-state.json"], GPUpdaterLaunchArguments());
    if (path == nil) return 3;
  } else {
    NSData *data = [NSJSONSerialization dataWithJSONObject:GPUpdaterLaunchArguments() options:0 error:NULL];
    fwrite([data bytes], 1, [data length], stdout);
  }
  [pool drain]; return 0;
}
