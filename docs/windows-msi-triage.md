# Windows MSI Triage

## Primary Outputs
After `package -Backend msi`, inspect these first:

- the main package log under `dist/logs/package-msi/`
- `<artifact-base>.diagnostics.txt`
- `<artifact-base>.metadata.json`
- the installed-payload notice report under `metadata/THIRD-PARTY-NOTICES.txt`

After `validate -Backend msi`, inspect:

- the main validation log under `dist/logs/validate-msi/`
- `install.log`
- `uninstall.log`

## Common Failure Areas

### Launcher Compilation
Symptoms:
- missing `clang`
- missing `windres`
- launcher EXE not generated

First checks:
- confirm MSYS2 `CLANG64` tools are installed
- confirm the configured staged `.ico` exists when `iconRelativePath` is set
- compiler or linker warnings written to stderr are logged but should not fail
  packaging by themselves; treat a nonzero native exit code as the actual
  failure signal

### Runtime Closure
Symptoms:
- package stops with an unresolved dependency failure
- smoke launch starts but app process never appears

First checks:
- inspect `UnresolvedDependencies` in `<artifact-base>.metadata.json`
- inspect `runtime.closureMissingGroups` in `<artifact-base>.metadata.json`
- inspect grouped target and missing-DLL summaries in
  `<artifact-base>.diagnostics.txt`
- confirm `runtimeSearchRoots` covers the intended GNUstep runtime tree
- use `ignoredRuntimeDependencies` only for genuinely optional imports
- use `unresolvedDependencyPolicy=warn` only as an explicit compatibility escape hatch

If diagnostics name a target under `runtime/lib/...` rather than `runtime/bin/`,
the missing dependency is coming from a runtime-extension DLL such as a GNUstep
bundle, theme, or plugin.

### App Exits Soon After the Smoke Launch
Symptoms:
- `MSI smoke failed: the packaged application exited within N seconds of
  launch (exit code ...)`

The smoke launch runs the installed launcher the way a clean machine would:
the build toolchain (MSYS2, its `clang64`/`mingw64`/`ucrt64` trees and the
managed gnustep-cli-new root) is taken off `PATH` and `GNUSTEP_*` variables
are unset, and the app has to keep running for `validation.smoke.stayAliveSeconds`
(default 5). An app that starts on the build host but not here is using
something from the toolchain that the package doesn't ship.

First checks:
- run the installed app's executable under the launcher's environment and
  read its stderr; on Windows an uncaught Objective-C exception shows only as
  `libc++abi: terminating due to uncaught exception of type @id`, so break on
  `objc_exception_throw` in a debugger to read its reason
- GNUstep's tools: gnustep-gui starts `gdnc` at launch and `make_services`
  on a first launch, and the pasteboard needs `gpbs`. Stage them where the
  runtime's `GNUstep.conf` tools paths point
- gnustep-gui's shared resources (`Images`, `KeyBindings`, `ColorPickers`...)
  and the bundled themes must sit under a library path the runtime's
  `GNUstep.conf` names; the packager stages themes under
  `runtime/lib/GNUstep/Themes`

### WiX Bootstrap or Build
Symptoms:
- `heat`, `candle`, or `light` failures
- MSI never appears in `dist/packages`

First checks:
- confirm WiX download or local tool bootstrap succeeded
- inspect the generated WiX sources under the temp work root recorded in the
  metadata sidecar
- if ICE execution is broken on the host, reproduce with
  `GP_WIX_SUPPRESS_ICES=ICE01,ICE02,...` only as an explicit local override,
  not as a default repo policy
- if the host cannot execute any ICE actions at all, `GP_WIX_SKIP_VALIDATION=1`
  is the last-resort local override

### Signing
Symptoms:
- launcher or MSI signing fails

First checks:
- verify `GP_SIGN_*` environment variables or manifest signing settings
- confirm `signtool.exe` is discoverable

### Validation
MSI validation installs the package with `msiexec`, checks the installed files,
starts the app if `validation.smoke.enabled` is on or `-RunSmoke` is passed,
and uninstalls it. It runs at the end of `run-packaging-pipeline.ps1`, in the
account that runs the pipeline. Run it on a disposable machine or in a separate
Windows account.

- **On a shared machine, or your own, pass `-SkipBackendValidation`.** Then
  nothing checks that the MSI installs, starts and uninstalls, or audits the
  installed DLLs and required content. Check those somewhere else before a
  release.
- Turning off `validation.smoke.enabled` only stops the app from being started.
  The MSI is still installed and uninstalled.
- The app doesn't know it's a test. When it's started, it can write to that
  account's real settings, and uninstalling doesn't undo that.
- Files made after the install can stay behind. For example, GNUstep's
  `make_services` writes `.GNUstepAppList` and `.GNUstepServices` into the
  app's own Library folder on a first launch, if that's where its
  `GNUstep.conf` points. Creating both files in the stage step lets the MSI
  remove them.

Validation refuses to install, and changes nothing, when:
- a product with the same `upgradeCode` is installed or advertised for this
  user or for the machine. It would be replaced and then removed.
- the app's launcher or executable is already in the install folder without an
  installed product
- it can't tell, for example because the package can't be read or its
  `UpgradeCode` isn't the manifest's

If a check fails after the install, validation uninstalls the product, but only
if its own `msiexec` reported success and Windows Installer lists the product as
installed. Otherwise it leaves everything alone and warns that the app may still
be installed. The first failure is the one reported.

These are checks, not a lock. Another installer that runs at the same time can
still install the app after the check, and then be replaced or removed. Copies
in other Windows accounts aren't looked for. If validation is stopped partway,
such as with Ctrl+C, nothing is cleaned up: look in Settings > Apps > Installed
apps.

Symptoms:
- install/uninstall exit code failures
- smoke timeout
- packaged app never stays running
- validation reports an installed runtime-closure audit failure before smoke
- validation reports a launcher success but no packaged app process observed

First checks:
- inspect `install.log` and `uninstall.log`
- compare expected install path, launcher path, and app path in the validation
  log
- inspect the validation log for `Installed runtime audit:` lines; these now
  group missing non-system dependencies by the DLL that required them
- if the reported import is a standard Windows OS library such as
  `dwrite.dll`, `gdiplus.dll`, `msimg32.dll`, `opengl32.dll`, `usp10.dll`,
  `winhttp.dll`, `winspool.drv`, or `wsock32.dll`, treat that as a backend
  classification gap rather than a consumer staging miss
- if the smoke failure includes `Launcher error:`, that is the message the
  launcher would have shown in its error dialog (see below)

### Launcher Errors On Headless Hosts
The generated launcher normally reports a launch error in a modal dialog. On a
CI runner or any other unattended host, nobody can dismiss that dialog, so a
failed launch would look like a smoke timeout with no message.

The launcher therefore has a non-interactive mode. It is on when:

- `GP_LAUNCHER_NONINTERACTIVE` is set to any value other than `0`, or
- the launcher runs without a visible desktop (a non-interactive window station,
  such as a service session)

In that mode, the launcher writes `<display name>: <message>` to stderr, appends
it to the file named by `GP_LAUNCHER_ERROR_LOG` when that variable is set, and
exits with a nonzero code without showing a dialog. Interactive launches by
users still show the dialog.

MSI validation's smoke launch turns this mode on and puts the launcher's message
in the failure as `Launcher error: ...`. To reproduce a launch failure outside
validation, run the installed launcher from PowerShell:

```powershell
$env:GP_LAUNCHER_NONINTERACTIVE = "1"
$p = Start-Process "<install path>\<launcher>.exe" -PassThru -Wait -RedirectStandardError launcher-error.txt
$p.ExitCode
Get-Content launcher-error.txt
```

## Reproduction Commands

```powershell
./scripts/gnustep-packager.ps1 -Command package -Manifest packaging/package.manifest.json -Backend msi
./scripts/gnustep-packager.ps1 -Command validate -Manifest packaging/package.manifest.json -Backend msi -RunSmoke
```
