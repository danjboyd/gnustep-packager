# Updater Consumer Guide

## Goal
Add update discovery and application to a GNUstep GUI app without teaching the
app to scrape GitHub releases or replace its own executable in process.

The intended split is:

- `GPUpdaterCore`
  load packaged config, read the published feed, compare versions, and persist
  user choices
- `GPUpdaterUI`
  optional default AppKit experience for `Check for Updates...`, prepare
  progress, restart-to-update, and failure states
- `gp-update-helper`
  separate executable that downloads, verifies, applies, and relaunches updates

## What The App Ships
An app that adopts the default path should ship:

- `libGPUpdaterCore.a`
- optionally `libGPUpdaterUI.a`
- `gp-update-helper` beside the main executable or under `Helpers/`
- the packaged runtime config emitted by `gnustep-packager`

Expected helper locations:

- `<app-executable-dir>/gp-update-helper`
- `<app-executable-dir>/Helpers/gp-update-helper`
- `<app-executable-dir>/gp-update-helper.exe`
- `<app-executable-dir>/Helpers/gp-update-helper.exe`

If the helper lives elsewhere, set `GPStandardUpdaterController.helperPath` or
implement the delegate override.

## Manifest Requirements
Enable updater metadata in the manifest and give each enabled backend a stable
feed URL.

Example:

```json
{
  "updates": {
    "enabled": true,
    "provider": "github-release-feed",
    "channel": "stable",
    "minimumCheckIntervalHours": 24,
    "startupDelaySeconds": 15,
    "publicEDKey": "<your base64 Ed25519 public key>",
    "github": {
      "owner": "example-org",
      "repo": "my-gnustep-app",
      "tagPattern": "v{version}",
      "releaseNotesUrlPattern": "https://github.com/{owner}/{repo}/releases/tag/{tag}"
    }
  },
  "backends": {
    "msi": {
      "enabled": true,
      "updates": {
        "feedUrl": "https://example-org.github.io/my-gnustep-app/updates/windows/stable.json"
      }
    },
    "appimage": {
      "enabled": true,
      "updates": {
        "feedUrl": "https://example-org.github.io/my-gnustep-app/updates/linux/stable.json",
        "embedUpdateInformation": true,
        "releaseSelector": "latest"
      }
    }
  }
}
```

`publicEDKey` is required: packaging fails without it. Make an Ed25519 key pair
for the app, put the public half here and keep the private half as a secret of
your release job. After packaging, that job signs every asset in the feed. An
app refuses an update that isn't signed with its key. See
[updater-release-publishing.md](updater-release-publishing.md#signing-the-feed).

For files on your own server instead of GitHub, see
[update-feed-contract.md](update-feed-contract.md#self-hosted-updates).

The package step will then emit:

- bundled runtime config: `metadata/updates/gnustep-packager-update.json`
- package-side feed sidecar: `<artifact>.update-feed.json`
- AppImage-native update info and `.zsync` output when enabled

## Minimal App Integration
With the standard UI layer, the app only needs to create a controller, start
it on launch, and wire one menu action.

```objc
#import <GPUpdater.h>
#import <GPStandardUpdaterController.h>

@interface AppDelegate () <GPStandardUpdaterControllerDelegate> {
  GPStandardUpdaterController *_updaterController;
}
@end

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
  NSError *error = nil;
  _updaterController = [[GPStandardUpdaterController alloc] initWithPackagedConfiguration:&error];
  if (_updaterController == nil) {
    NSLog(@"Updater disabled: %@", [error localizedDescription]);
    return;
  }

  [_updaterController setDelegate:self];
  [_updaterController start];
}

- (IBAction)checkForUpdates:(id)sender {
  [_updaterController checkForUpdates:sender];
}
```

See the downstream code snippet in
`examples/downstream/objc/AppDelegate+Updates.m`.

## Default UX
The standard UI layer behaves as follows:

- automatic checks stay quiet when the app is already current
- manual checks show an explicit up-to-date or failure dialog
- update-available prompts offer `Install Update`, `Later` and `Skip This Version`;
  when the release has notes, the third button is `More...`, which offers
  `View Changes` (then back to the prompt), `Back` and `Skip This Version`
  (GNUstep's alert panel shows at most three buttons)
- install preparation happens through `gp-update-helper`
- once preparation finishes, the UI shows `Restart and Install`
- AppImage installs fall back to a manual-download path when the current file
  cannot be replaced safely
- the update is installed after the app quits, and when that fails (msiexec
  refuses, as it does under `DisableMsi`, or the AppImage can't be replaced)
  the version still installed starts again, and `-start` shows
  `Update Not Installed` with the reason in plain words (msiexec's exit code
  explained), the installer's log, and a button to download the installer or
  AppImage by hand, then clears the helper's state
- when a policy on the computer refused the installer (msiexec's 1625 or 1260),
  that message has no download button, and automatic checks don't offer that
  version again or ask the delegate about it; `-checkForUpdates:` still offers
  it, with the reason, and a newer version is offered as usual. Without the
  standard UI, use `-recordFailedInstall:` and `-policyRefusalForVersion:`

Vendored copies that build `GPUpdaterCore` without its `Makefile` need to add
`Source/GPUpdaterApplyOutcome.m` and `Source/GPUpdaterPrivateFile.m`, and those that build `GPUpdaterUI` without
its `Makefile` need `Source/GPUpdaterUIShell.c`. On Windows the UI opens URLs
(release notes, the installer download) with `ShellExecuteW`, since GNUstep's
`NSWorkspace` has no http(s) handler there; link the app with `-lshell32`.

### Restarting With The Same Arguments (Linux AppImage)
By default the app restarts with no arguments after an update. To restart it
with the ones the user gave, such as a file to open, capture them first thing
in `main`, before `NSApplicationMain` or anything that reads the defaults:

```objc
NSAutoreleasePool *pool = [NSAutoreleasePool new];
if (!GPUpdaterCaptureLaunchArguments(argc, argv)) {
  NSLog(@"The launch arguments can't be kept for an update.");
}
```

- `launch.arguments` from the manifest are left out, since the new version's
  `AppRun` adds its own. That needs an AppImage built with packager v0.1.29 or
  later.
- It fails for more than 128 arguments, one over 32 KiB, more than 64 KiB in
  all, or text that isn't UTF-8. The app then restarts without arguments.
- Until the next launch clears them, the arguments are in the update's plan and
  script, which only the user can read. They aren't logged. On a file system
  without locks they stay until another update replaces them.
- An argument that does something once, such as an import, does it again after
  an update.
- If you set `helperStateDirectory`, it must be a folder only the user can
  write to: the update is run from there.
- On Windows the app still restarts without arguments.

## Customization Hooks
`GPStandardUpdaterControllerDelegate` can override:

- whether a result should be shown
- alert titles and message text
- release-note presentation
- helper path resolution

Check timing stays in the packaged config generated from the manifest:

- `updates.minimumCheckIntervalHours`
- `updates.startupDelaySeconds`

## Testing Against Another Feed
To try an update without publishing it, point an installed app at another
feed, without editing its packaged configuration:

- the `GP_UPDATER_FEED_URL` environment variable, or else
- the `GPUpdaterFeedURL` user default (`defaults write <app> GPUpdaterFeedURL <url>`)

This is for testing only. The URL must be `https://`, `http://` to `localhost`,
`127.0.0.1` or `[::1]` (a feed served on the test machine), or `file://`; any
other value is ignored. Both cases are logged (`GPUpdater: TESTING: the update
feed is overridden by ...`, or `GPUpdater: ignoring the test feed in ...`).
Signature checks still apply.

## Linux Notes
The AppImage path is intentionally ecosystem-friendly:

- the helper downloads the whole replacement AppImage and verifies its signature
  itself. It doesn't use `appimageupdatetool`, which checks only the `.zsync`
  file's hashes, so in-app updates don't get delta downloads
- if the AppImage's directory is not writable, the helper reports a
  manual-download result instead of moving files behind the user's back
- the update is applied by a `/bin/sh` script the helper writes while the app
  runs, not by the helper: the helper is inside the AppImage, whose mount goes
  when the app quits
- inside a Flatpak the updater is off; Flatpak updates the app

That lets AppImageLauncher, AppImageUpdate, and Gear participate without
becoming hard requirements.

## Known Limits
- The helper's download progress is machine-readable, but the default helper
  implementation currently reports phase transitions plus completion rather than
  streaming byte-by-byte progress.

Related docs:

- [update-architecture.md](update-architecture.md)
- [update-feed-contract.md](update-feed-contract.md)
- [updater-helper-contract.md](updater-helper-contract.md)
- [updater-release-publishing.md](updater-release-publishing.md)
