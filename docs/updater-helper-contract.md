# Updater Helper Contract

## Purpose
`gp-update-helper` is launched by the app-facing updater UI through two JSON
contracts:

- a helper plan written by the app
- a helper state file updated by the helper

The helper plan is intentionally runtime-oriented. It is not emitted by the
packager directly.

## Helper Plan
Example document:

```json
{
  "formatVersion": 1,
  "package": {
    "id": "com.example.MyGNUstepApp",
    "name": "MyGNUstepApp",
    "displayName": "My GNUstep App",
    "currentVersion": "1.2.2",
    "backend": "appimage",
    "channel": "stable",
    "publicEDKey": "base64 Ed25519 public key (required; without it the helper refuses the update)"
  },
  "release": {
    "version": "1.2.3",
    "tag": "v1.2.3",
    "releaseNotesUrl": "https://github.com/example-org/my-gnustep-app/releases/tag/v1.2.3"
  },
  "asset": {
    "backend": "appimage",
    "platform": "linux-x64",
    "kind": "appimage",
    "name": "MyGNUstepApp-1.2.3-x86_64.AppImage",
    "url": "https://github.com/example-org/my-gnustep-app/releases/download/v1.2.3/MyGNUstepApp-1.2.3-x86_64.AppImage",
    "sha256": "abc123...",
    "edSignature": "base64 Ed25519 signature of the file (required)",
    "versionSignature": "base64 Ed25519 signature of the version message for this package, version, channel, platform and sha256 (required; see update-feed-contract.md)",
    "sizeBytes": 12345678,
    "updateInformation": "gh-releases-zsync|example-org|my-gnustep-app|latest|MyGNUstepApp-*x86_64.AppImage.zsync",
    "zsync": {
      "url": "https://github.com/example-org/my-gnustep-app/releases/download/v1.2.3/MyGNUstepApp-1.2.3-x86_64.AppImage.zsync"
    }
  },
  "currentExecutablePath": "/home/user/Applications/MyGNUstepApp.AppImage",
  "execution": {
    "stateFile": "/tmp/gnustep-packager-updater/com.example.MyGNUstepApp/update-state.json",
    "workingRoot": "/tmp/gnustep-packager-updater/com.example.MyGNUstepApp",
    "relaunchExecutablePath": "/home/user/Applications/MyGNUstepApp.AppImage",
    "linux": {
      "currentAppImagePath": "/home/user/Applications/MyGNUstepApp.AppImage"
    }
  }
}
```

`execution.owner` identifies the app process that prepares the update. The
helper copies it to `apply.owner` in the state, and the app installs only an
update that is its own.

`execution.relaunchArguments` is optional: an array of strings the app is
restarted with, used for AppImages only. The helper refuses a list that isn't
valid (see `updater-consumer-guide.md` for the limits).

Reference fixture:

- `updater/contracts/helper-plan.example.json`

## State File
Example document:

```json
{
  "formatVersion": 1,
  "status": "readyToApply",
  "message": "Restart to finish applying the new AppImage.",
  "updatedAt": "2026-04-06T18:45:00Z",
  "downloadedPath": "/tmp/gnustep-packager-updater/com.example.MyGNUstepApp/downloads/4f1c0c1e-example/update.AppImage",
  "apply": {
    "mode": "appimage-replace",
    "currentAppImagePath": "/home/user/Applications/MyGNUstepApp.AppImage",
    "script": "/tmp/gnustep-packager-updater/com.example.MyGNUstepApp/downloads/4f1c0c1e-example/apply-appimage.sh",
    "owner": {
      "pid": 4242,
      "processStart": "1234567"
    }
  },
  "progress": {
    "fractionCompleted": 1.0,
    "bytesReceived": 12345678,
    "bytesExpected": 12345678
  }
}
```

Reference fixture:

- `updater/contracts/helper-state.example.json`

`apply.script` is there for an AppImage (the state for an MSI has none). An app
with its own updater screens doesn't read it or guess its place: it calls
`claimInstallInDirectory:version:backend:downloadURL:script:error:` just before
quitting, and runs the script that returns with `/bin/sh` and its own process ID
as the argument. On an error it shows the message and doesn't quit.

`downloadedPath` is the helper's own choice: a new folder under
`<workingRoot>/downloads` for each run, holding `update.msi` or
`update.AppImage`. It doesn't use the asset's `name`, which must be a plain
file name (no path, no `:`), or the helper refuses the update. A download that
fails verification is deleted.

A failed install keeps the installer's exit code as a number, so the app can
say what it means:

```json
{
  "formatVersion": 1,
  "status": "failed",
  "message": "MSI installation failed.",
  "error": {
    "message": "msiexec exit code 1625; see msiexec.log beside the state file",
    "exitCode": 1625
  }
}
```

## Install Request
The update is installed after the app quits. Then the app is started again, the
new version or, after a failed install, the one still there. It is started
once, after the state is written, and not at all when it's no longer there. So
that it can tell what happened, before quitting to install the app writes
`apply-request.json` beside the state file:

```json
{
  "formatVersion": 1,
  "version": "1.2.3",
  "backend": "msi",
  "downloadUrl": "https://github.com/example-org/my-gnustep-app/releases/download/v1.2.3/MyGNUstepApp-1.2.3.msi"
}
```

At its next launch the app reads the request with the state
(`GPUpdaterApplyOutcome`): a `failed` state is reported to the user, with the
installer's log (`msiexec.log` or `apply-appimage.log`) and the download URL,
and then the request, state and plan are removed. An `applying` state is left
alone, since the installer may still be running. Without a request, a
`failed` state is from preparing, which the app showed at the time, and is not
reported again.

## Several Processes of One App
An app that runs a process for each window shares one state directory between
them. The app records the process that prepares the update in the plan, as
`execution.owner`: its `pid`, and `processStart`, which tells it from a later
process given the same ID. The helper ignores both. At launch, while that
process is running, another process of the app leaves the request, state, plan
and downloads alone. It also leaves them alone for 150 seconds after an
install request, while the helper may not have started yet.

The app holds a lock on `update.lock`, in the same directory, while it writes
the plan or clears the directory at launch. The file stays there.
If the app can't get the lock within two seconds, the plan isn't written and the
app asks the user to try again. Only a file system with no locks at all does
without, and there the app doesn't clear the directory at launch.

## Supported Status Values
- `preparing`
- `downloading`
- `readyToApply`
- `applying`
- `completed`
- `manualActionRequired`
- `failed`

## Supported Apply Modes
- `msi-install`
- `appimage-update` (no longer produced: AppImages are downloaded and verified
  by the helper, and the apply step keeps this mode only for older state files)
- `appimage-replace`
- `manual-download`

## Invocation Shape
Prepare phase:

```text
gp-update-helper --mode prepare --plan <plan.json> --state-file <state.json>
```

Apply phase:

```text
gp-update-helper --mode apply --plan <plan.json> --state-file <state.json> --wait-pid <pid>
```

Dry-run support:

```text
gp-update-helper --dry-run --mode prepare --plan <plan.json> --state-file <state.json>
```

## Behavioral Rules
- The helper owns download, verification, and apply steps.
- The app owns user prompts and decides when to request apply.
- MSI upgrades are handed off to `msiexec`, not applied by replacing binaries in
  place.
- AppImage replacement only happens when the currently running AppImage path is
  writable.
- If AppImage replacement is not safe, the helper reports
  `manualActionRequired` and leaves the downloaded file in a stable location.
