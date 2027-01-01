# Changelog

## Unreleased

### Documentation
- The notes for v0.1.29 and the helper contract now say what an app with its own
  updater screens has to change since v0.1.29.

## v0.1.37

### Upgrading
Change `@v0.1.36` to `@v0.1.37` in your `uses:` lines. No manifest or code has
to change. The fix is in the new MSI, so it also protects updates from versions
that are already installed.

### Fixed
- MSI: when an update fails late or is cancelled, the old version is put back.
  Before, it had been removed already, and neither version was left. During an
  update Windows now keeps the old files until the new ones are in place, which
  takes more disk space.

## v0.1.36

### Upgrading
Change `@v0.1.35` to `@v0.1.36` in your `uses:` lines. No manifest has to
change. Apps with the updater need no code change, and `GPUpdaterCore` has no
new files. MSI validation is stricter: a build fails if its shortcut, "Open
with" entry or URL scheme doesn't start the installed app, or stays behind after
uninstalling.

### Changed
- Updater: after a failed install the app starts again, in the version still
  installed, and says why the update failed. Before, it stayed closed until the
  user opened it. This works in updates started from a version built with this
  release.
- Updater: when a policy on the computer refuses an installer (msiexec's 1625 or
  1260), automatic checks don't offer that version again. Check for Updates
  still does, with the reason, and newer versions are offered as usual. The
  failure message no longer suggests downloading the installer.

### Added
- MSI validation checks the Start menu shortcut, the "Open with" entry and the
  URL schemes: that they start the installed app, and that uninstalling removes
  them. It warns about files the app leaves in its install folder.

## v0.1.35

### Upgrading
Change `@v0.1.34` to `@v0.1.35` in your `uses:` lines. No manifest has to
change. AppImages get a few more licence texts. If your manifest has notices
only for the toolchain's GNUstep libraries, you can remove them.

### Added
- AppImages get the licence texts of the libraries the gnustep-cli-new toolchain
  builds itself: GNUstep Base, CoreBase, GUI and Back, libobjc2 and libdispatch.
  Until now the build only warned that they were missing. Notices of your own
  for them still work, and can go.
- `compliance.requireLicenseTexts: true` fails an MSI or AppImage build when a
  packaged library has no licence text. Without it the build warns, as before.
- `collect-sources.ps1 -ToolchainSources` takes the source of the libraries a
  GNUstep toolchain built from the toolchain's own source archive. No toolchain
  release has one yet.

### Changed
- Updater: an error after Install Update, such as a failed download, is titled
  "Update Not Installed" instead of "Update Check Failed".
- The provenance file and the licence check include GNUstep's back end on Linux
  (`libgnustep-back-032`), which has no `.so` ending.

### Fixed
- Updater: the Windows error about a download path that is too long shows the
  path with backslashes only.
- `collect-sources.ps1` takes several files separated by commas when it is run
  with `pwsh -File`, which passes them as one text.
- The example workflow for releases with updates published its feed unsigned,
  and apps refuse an unsigned update. It now has a step for your signing script
  and checks the result. If you copied it, add both steps.
- The setup and updater guides cover signed feeds, arm64 AppImages and what MSI
  validation does to the computer it runs on.

## v0.1.34

### Upgrading
Change `@v0.1.33` to `@v0.1.34` in your `uses:` lines. No manifest has to
change. If something other than the packager writes your update feed, check
that each entry's `kind` is text or left out.

### Added
- Reusable workflow: `upload-logs-only: true` keeps the logs of a build whose
  `upload-artifacts` is `false`. Such a build kept nothing before, and still
  does by default.
- The workflow's `-logs` and `-validation` artifacts never contain the package
  or an unpacked copy of it.

### Fixed
- Updater: Install Update works when the feed's entry has no `kind`. Before, it
  did nothing. An entry whose `kind` isn't text (null, a number or a list) is
  no longer offered; it could never be installed. The packager's own feeds
  always have a `kind`.
- The licence texts the packager supplies for gnutls and p11-kit are named
  after the releases MSYS2 ships now (3.8.14 and 0.26.6). The texts are the
  same.

## v0.1.33

### Upgrading
Change `@v0.1.32` to `@v0.1.33` in your `uses:` lines. An MSI whose manifest
lists more than one `launch.pathPrepend` folder, with the same program or DLL
name in several of them, now finds the first folder's copy instead of the
last's. To keep the old result, reverse the list. See
[docs/msi-launcher-design.md](docs/msi-launcher-design.md#path-order).

### Changed
- MSI: the launcher searches `launch.pathPrepend` folders in the order listed,
  as the AppImage does. The last one listed was searched first before.
- The theme report inside the package takes its `generatedAt` date from
  `SOURCE_DATE_EPOCH` when that is set, for AppImages meant to be
  reproducible. Files beside the package keep the real time.
- `scripts/run-gui-isolated.sh` runs openbox on its private display when it's
  installed, so windows get the keyboard focus as on a desktop. Without it,
  the script says so.

### Added
- `integrations.urlSchemes` makes an app open links with its own URL scheme
  (`myapp://...`): the MSI registers the scheme for its install scope, and the
  AppImage's desktop entry declares it. The URL is the app's launch argument.
- MSI packaging checks the GNUstep runtime libraries in the install tree
  against the gnustep-cli-new toolchain the app was built with
  (`GP_GNUSTEP_CLI_ROOT`). A `gnustep-base`, `gnustep-gui`, back bundle or
  `libobjc` library that the root doesn't have, or that differs from the
  root's copy, is a warning, for example a `gnustep-base-1_31.dll` left beside
  `gnustep-base-1_32.dll` after MSYS2's GNUstep 1.32/0.33 update. Set
  `backends.msi.validation.requireToolchainLibraries: true` to fail instead.
- Provenance (`gnustepVersions.packages`) records the MSYS2 GNUstep package
  versions from a Windows root's pacman database, so an MSI says which build
  of a release it shipped (MSYS2's `1.31.1-9` or gnustep-cli-new's
  `1.31.1-10.5`). A Windows component inventory that says `TBD` no longer
  counts as built from source.
- An MSI now has the licence texts of giflib, gmp, gnutls, libidn2, libxslt,
  nettle and p11-kit, whose MSYS2 packages ship none. The packager carries
  them, unchanged from each project's source release (`licenses/msys2`).
- MSI: the WiX zip the packager downloads must have the expected SHA-256. For
  another WiX, set `backends.msi.wix.sha256` with `downloadUrl`.

### Fixed
- AppImage: a backslash in an `environment` value, a launch argument or an
  app default written into AppRun reached the app doubled (`C:\a` became
  `C:\\a`), and a string app default holding a `"` was never seeded,
  because `defaults write` refused the broken literal. An empty `environment`
  value no longer stops the build, and text such as `__GP_TOKEN_0__` in a
  value is no longer replaced with an AppRun root variable.
- DMG: an `hdiutil` call that fails with "Resource busy" is retried up to
  three more times, waiting 5, 10 and 15 seconds, and each retry is logged.
  The disk-image service on hosted macOS runners sometimes still holds an
  earlier image, and that failed a build that would have passed a moment later.
  Other `hdiutil` errors still fail at once.
- On Windows, an update whose download path is longer than Windows allows says
  that. It said the folder could not be created before.

## v0.1.32

### Upgrading
Change `@v0.1.31` to `@v0.1.32` in your `uses:` lines. No manifest has to
change. On Windows, users whose temporary folder's path has a non-ASCII letter
have to install your first release with this version by hand: the installed
version's own helper does the updating, and theirs can't start.

### Fixed
- `collect-sources.ps1` collects the source of a Windows toolchain's GNUstep
  libraries, libobjc2 and libdispatch when they are MSYS2's own unchanged
  builds. It listed them all as missing before. Build the package with this
  version first: its provenance file records this as `msys2Build`.
- On Windows, `gp-update-helper` reads `--plan` and `--state-file` paths with
  non-ASCII letters. It exited with its usage line before, so an update could
  not start for a user whose temporary folder's path has such a letter, as
  under `C:\Users\José`.
- When a prepared update's files are gone, the updater says so. It blamed
  another window before.

## v0.1.31

### Upgrading
Change `@v0.1.30` to `@v0.1.31` in your `uses:` lines. No manifest has to
change. To make a source archive of an AppImage, build it with this version:
v0.1.30's provenance file doesn't name the launcher.

### Fixed
- `collect-sources.ps1` collects the source of the AppImage launcher and of the
  libfuse and squashfuse in it. v0.1.30 left them out and didn't list them as
  missing. The provenance file has the launcher's commit as `launcherCommit`.
- `scripts/run-gui-isolated.sh` gives the program its own temporary directory.
  It could reach the user's running GNUstep services before, the clipboard
  included.

### Documentation
- `docs/manifest.md` says which manifest paths start from the manifest's folder
  and which from `workingDirectory`.

### Known limits
- GNUstep's `gdnc` stays for about 15 seconds after an AppImage closes, then
  quits by itself. If the app starts again before that, it uses the same one.

## v0.1.30

### Upgrading
Change `@v0.1.29` to `@v0.1.30` in your `uses:` lines. No manifest has to
change. A source archive needs packages built with this version.

### Added
- The provenance file lists every bundled library under `runtimeLibraries`,
  with its hash and the exact source package it was built from, if known.
- `scripts/collect-sources.ps1` puts the source code of a release's bundled
  libraries in one archive to publish beside it. See
  `docs/compliance-notices.md`.

### Changed
- Downloads name `gnustep-packager` as the program asking. Some sites refuse a
  request without a name.

### Known limits
- `collect-sources.ps1` lists the GNUstep libraries of a gnustep-cli-new
  toolchain as missing, because their source can carry patches. Add it yourself
  for now.
- It doesn't cover DMGs.

## v0.1.29

### Upgrading
Change `@v0.1.28` to `@v0.1.29` in your `uses:` lines. No manifest has to
change. If your app builds its own copy of the updater, read "Changed" and the
first item of "Fixed" first.

An app with its own updater screens, on `GPUpdaterCore` without `GPUpdaterUI`,
has to change its code: write the plan with `writePlan:inDirectory:error:`, and
call `claimInstallInDirectory:version:backend:downloadURL:script:error:` just
before quitting. For an AppImage, run the script that call returns. It is no
longer `apply-appimage.sh` in the state folder, and an app that still runs that
one quits without installing or reopening.

### Added
- Updater (Linux AppImage): an app that calls `GPUpdaterCaptureLaunchArguments`
  at startup restarts after an update with the arguments the user gave. Apps
  that don't call it restart without arguments, as before.

### Fixed
- Updater: when two windows of an app that runs a process for each window have
  both prepared an update, restarting one no longer installs the other's. It
  says so and stays open. If you ship your own helper, it must now copy the
  plan's `execution.owner` to `apply.owner` in the state, or the app won't
  install the update.
- A build no longer waits forever when the download of `appimagetool`, WiX or
  an `msys2-package-urls` package stalls. An attempt ends when no data arrives
  for 60 seconds, and there are three. The error names the URL.

### Changed
- Updater: copies that build `GPUpdaterCore` without its `Makefile` need to add
  `Source/GPUpdaterPrivateFile.m`.

### Known limits
- The first update to a version with this change can't keep the arguments,
  because the old version installs it. Later updates can.
- When a window refuses to restart, the alert's title is "Update Check Failed".
  Its text gives the real reason.

## v0.1.28

### Upgrading
Change `@v0.1.27` to `@v0.1.28` in your `uses:` lines. No manifest has to
change.

### Fixed
- Windows packages now get the licence texts of the libraries that come from
  the GNUstep toolchain. Until now a DLL's package was only found if MSYS2 on
  the build machine had it installed too, so an app that takes its whole
  runtime from the toolchain got no texts at all.
- ICU's licence text is found.

### Added
- `libraries` on a `compliance.runtimeNotices` entry lists the libraries the
  notice covers, so that one notice can take several out of the missing-licence
  warning. `"libobjc"` or `"libobjc.so"` is enough for `libobjc.so.4.6`, there
  and in the notice's own name.

### Known limits
- MSYS2's packages of giflib, gmp, gnutls, libidn2, libxslt, nettle and
  p11-kit have no licence file, so the warning still names their DLLs. On Linux it still names
  the GNUstep toolchain's own libraries.
- MSYS2's GNUstep Base package has only the GPL's text, although the library is
  under the LGPL. The LGPL's text comes with the GNUstep GUI package. If you
  ship Base without GUI, stage Base's `COPYING.LIB` yourself.

## v0.1.27

### Upgrading
Change `@v0.1.26` to `@v0.1.27` in your `uses:` lines. No manifest has to
change. Your packages get larger by the licence texts, and the build may warn
about libraries that have none.

### Added
- MSI and AppImage packages now carry the licence texts of the third-party
  runtime libraries in them, taken from the MSYS2, Debian or Ubuntu package or
  the GNUstep toolchain that each library came from. `THIRD-PARTY-NOTICES.txt`
  lists those packages. See `docs/compliance-notices.md`.
- A warning names each library without a licence text, and says whether no
  installed package was found or the package has no licence file.

### Known limits
Read the warning in your own build. For each library it names, stage the
licence file and list it in `compliance.runtimeNotices`. In a trial with one
app these had no text:

- **Linux:** `libBlocksRuntime.so`, `libdispatch.so`, `libgnustep-base.so`,
  `libgnustep-gui.so` and `libobjc.so`, from the GNUstep toolchain.
- **Windows:** `gnustep-base-1_31.dll`, `gnustep-gui-0.dll`,
  `libBlocksRuntime.dll`, `libdispatch.dll`, `libcrypto-3-x64.dll`,
  `libssl-3-x64.dll`, `libgif-7.dll`, `libgmp-10.dll`, `libgnutls-30.dll`,
  `libhogweed-7.dll`, `libnettle-9.dll`, `libicudt78.dll`, `libicuin78.dll`,
  `libicuuc78.dll`, `libidn2-0.dll` and `libp11-kit-0.dll`.

## v0.1.26

### Upgrading
Change `@v0.1.25` to `@v0.1.26` in your `uses:` lines. No manifest has to
change, but some checks are stricter. Before you upgrade, check these:

- `manifest-check` now fails on a shell syntax error in a build, stage or
  bootstrap command, and on a `launch.pathPrepend` folder that's missing from
  an already staged app.
- MSI validation refuses to run where the app is already installed. Pass
  `-SkipBackendValidation` to build there.
- AppImage validation without `-RunSmoke` launches the app on a private
  display, which needs `Xvfb` and `xauth`.
- The theme report inside an MSI is now formatVersion 2.

### Added

- Manifest: `themeInputs[].licenses` ships a theme's own licence files. Each
  entry names a `file` in the theme's source, with an optional `name` and
  `license`. Provisioning copies it to
  `<metadataRoot>/licenses/themes/<theme>/`, and the MSI and AppImage list it
  in `THIRD-PARTY-NOTICES.txt` for the backends the theme applies to. A
  missing file fails a required theme. Before, an app had to copy a theme's
  licence in its own stage script.
- `themeInputs[].sourceSubdirectory`: where in the theme's source the build
  runs, for a repository that holds several themes (funthemes builds Gumdrop
  from `Themes/Gumdrop`). The default build and install command then runs
  there, with no `build.command` needed. It must be relative and can't
  contain `..`. A missing directory fails that theme input, and changing the
  value rebuilds rather than reusing the last result. The theme report
  records it.
- MSI: the payload's `metadata/gnustep-packager-theme-report.json` is now
  formatVersion 2, as in the AppImage, with `app`, `defaults` and `search`,
  and every theme in the payload, not only provisioned ones. Paths are
  relative to INSTALLDIR with forward slashes. The format was agreed with
  gnustep-themes (`docs/msi-theme-metadata.md`). There's no sidecar beside
  the `.msi` yet.
- Theme reports (AppImage and MSI): `defaults.store` names where the runtime
  keeps user defaults, read from its GNUstep.conf. It's `files` (with
  `userDefaultsDir` verbatim and `relative`), `registry` (`:REGISTRY:`), or
  `unknown` (`source: "build-default"`). It says what the build configured;
  whether a seed lands there belongs to validation, beside the artifact. The
  AppImage sidecar stays at schema 1 and carries the field.
- MSI validation, on a hosted runner: after the smoke launch, it checks
  that the launcher's GSTheme seed landed in the store the theme report
  names. It records the result as `themeDefaultsStore` in the MSI's
  `metadata.json`: `kind`, `configuredPath`, `foundPath`, `verified`,
  `checkedBy`, and the artifact's `sha256`. A miss is a warning, not a
  failure. Off a hosted runner the check is skipped.
- `manifest-check` reports shell syntax errors in the build, stage and
  bootstrap commands, without running them, and names the entry at fault. It
  also reports a `launch.pathPrepend` folder that's missing from an already
  staged app. Before, both passed the check and failed later in the pipeline.
  [docs/shared-cli.md](docs/shared-cli.md) says which shells it checks.
- AppImage: `gp-bin/gp-host-run PROGRAM [ARGUMENT...]` starts a host program,
  such as `ssh`, `git` or a shell, with the environment the AppImage was
  started with, not the bundled libraries and GNUstep. It stays in the current
  directory and replaces itself with the program.
  [docs/launch-contract.md](docs/launch-contract.md#restoring-the-callers-environment)
  has the details.
- Provenance: each ELF file now has `elfDeclared`, with its SONAME and the
  libraries it declares as NEEDED, so the record shows which Objective-C
  runtime a library was linked with. It doesn't say which files are loaded at
  run time. The existing fields are unchanged.

### Changed

- AppImage validation without `-RunSmoke` no longer opens the app on your
  screen. `validation.smoke.enabled` is on by default, so any validation on a
  desktop could do that. The launch now gets a private display, which needs
  `Xvfb` and `xauth`. If they're missing and you have a display, it is skipped
  with a warning, and `SmokeOutcome` is `skipped-no-private-display`. A CI job
  that starts its own display and relies on the manifest setting needs both
  tools too, or `-RunSmoke`, which works as before.
- Internal: host-dependency planning and the MSYS2 and apt installers moved
  from `scripts/lib/core.ps1` to `scripts/lib/host-setup.ps1`, unchanged.
  `core.ps1` dot-sources the new file, so callers still load `core.ps1` alone.
  [docs/core-library-layout.md](docs/core-library-layout.md) has the plan for
  the rest of the split.
- MSI: the launcher now searches `launch.pathPrepend` folders in the order
  listed, as the AppImage does. Before, the last one listed was searched first.
  **Compatibility:** this matters only if a manifest lists more than one folder
  and the same program or DLL is in several of them. Such a package now finds
  the first folder's copy; to keep the old result, reverse the list. See
  [docs/msi-launcher-design.md](docs/msi-launcher-design.md#path-order).

### Fixed

- MSI validation, which installs and then uninstalls the package, now asks
  Windows Installer first whether the app is already installed. It refuses if a
  product with the same `upgradeCode` is there, or if it can't tell, instead of
  replacing that copy and removing it. After a failed check, it uninstalls only
  an install it can confirm was its own. An installer running at the same time
  can still get past these checks. Pass `-SkipBackendValidation` to build where
  the app is installed. See
  [docs/windows-msi-triage.md](docs/windows-msi-triage.md#validation).

## v0.1.25

### Upgrading
Change `@v0.1.24` to `@v0.1.25` in your `uses:` lines. Nothing else has to
change.

### Added
- Updates from your own web server: `updates.provider: "static-https-feed"`,
  with `updates.static.assetBaseUrl` and an optional
  `updates.static.releaseNotesUrlPattern`, needs no `updates.github`. The new
  `scripts/publish-static-updates.ps1` checks a signed release and puts it into
  the server's folder, feed last. GitHub stays the default, and its output is
  unchanged. See
  [docs/update-feed-contract.md](docs/update-feed-contract.md#self-hosted-updates).

## v0.1.24

### Upgrading
Change `@v0.1.23` to `@v0.1.24` in your `uses:` lines. Nothing else has to
change unless your own PowerShell script calls `scripts/gnustep-packager.ps1`
directly (see below).

### Fixed
- `scripts/run-packaging-pipeline.ps1` now fails when the manifest is invalid.
  Before, it printed the problems, ran no step and still exited 0 under
  `pwsh -File`, so an old package in the output folder could pass for a new
  one. A failed build, stage, package or validation step already stopped it.
  If your own PowerShell script calls `scripts/gnustep-packager.ps1` directly
  (`& gnustep-packager.ps1 ...`), an invalid manifest now throws an error that
  stops your script, instead of setting `$LASTEXITCODE` to 1. Catch the error
  if you want to go on. Run with `pwsh -File`, it still exits 1.

## v0.1.23

### Upgrading
Change `@v0.1.22` to `@v0.1.23` in your `uses:` lines, then rebuild and
release your app if it uses the packager's updater.

### Fixed
- Updater: opening another window of an app that runs a process for each
  window no longer deletes an update the first window has ready to install, or
  has just quit to install. Versions since v0.1.10 have this fault.

## v0.1.22

### Upgrading
Change `@v0.1.21` to `@v0.1.22` in your `uses:` lines, then rebuild and
release your app if it uses the packager's updater.

### Fixed
- Updater, Windows: an update no longer fails with "could not be hashed" when
  the user's profile path has a non-ASCII letter, such as `C:\Users\Jürgen`.
  Installed copies with this fault can't update in the app, so those users
  have to install the next version by hand.
- Updater: a finished update's download is removed at the app's next launch.
  Since v0.1.21 each one stayed in a folder of its own.

## v0.1.21

### Upgrading
Change `@v0.1.20` to `@v0.1.21` in your `uses:` lines, then rebuild and
release your app if it uses the packager's updater. Installed copies get the
fix only when their users update.

### Security
- `gp-update-helper` keeps each download in a new folder of its own, under a
  name it chooses, and refuses an update whose asset name isn't a plain file
  name. A refused download is deleted.

### Changed
- `GPUpdaterDownloadToFile()` fails when its destination already exists,
  instead of replacing it.
- An AppImage left for manual installation is named `update.AppImage`.

## v0.1.20

### Upgrading
Change `@v0.1.19` to `@v0.1.20` in your `uses:` lines. Nothing else has to
change.

### Fixed
- When the account's Actions storage is full, the log, gnustep-cli-new and
  validation uploads now warn instead of failing a build that passed. The
  package upload still fails, since releases need it.

## v0.1.19

### Upgrading
Change `@v0.1.18` to `@v0.1.19` in your `uses:` lines. Nothing else has to
change. To save Actions storage, also set `upload-logs: failure` and a short
`log-retention-days`, such as 3.

### Added
- Reusable workflow inputs `upload-logs` (`always`, `failure` or `never`) and
  `log-retention-days`, to keep the log and validation artifacts from filling
  Actions storage. The defaults change nothing.

### Fixed
- The AppImage smoke launch no longer leaves the extracted app in the log
  folder. It made the `-logs` artifact as big as the app (77 MB for one app).

## v0.1.18

### Upgrading
Change `@v0.1.17` to `@v0.1.18` in your `uses:` lines. Nothing else has to
change. If a `perUser` MSI of yours was already installed with `ALLUSERS=1`,
that copy sits in the per-machine context, so a new per-user install won't
replace it: remove it from an elevated prompt with `msiexec /x {ProductCode}`,
which also removes the shared Start menu shortcut.

### Fixed
- A `perUser` MSI refuses a new install run with `ALLUSERS=1`. Before, it
  installed into the running user's LocalAppData and HKCU but put the shortcut
  in the all-users Start menu, pointing into that one profile. Repair, upgrade
  launched without `ALLUSERS=1`, and uninstall of an existing install still work.

## v0.1.17

### Upgrading
Change `@v0.1.16` to `@v0.1.17` in your `uses:` lines. Nothing else has to
change: the default toolchain stays gnustep-cli-new v0.1.8, stock. To show your
app's icon in catalogs such as App Library, upload the new
`<artifact-base>.icon.png` with your release assets (the
`package-release-with-updates.yml` example already does), and give it a PNG of
256x256 or larger (`package.icon`, or your AppImage/MSI PNG icon).

### Added
- App icons and summaries for catalogs (App Library). MSI and AppImage
  packaging copy the app's PNG icon beside the artifact as
  `<artifact-base>.icon.png`: the new optional `package.icon`, else a PNG
  `backends.appimage.iconRelativePath` or `backends.msi.iconRelativePath`.
  Packaging warns below 256x256 and fails on a `package.icon` that's missing or
  not a PNG. The update feed's `package` gains `icon {name, url, sha256, width,
  height}` and `summary` (from `package.summary`). Both are additive in
  formatVersion 1; the updater ignores them. Publish the `.icon.png` with the
  release; [docs/update-feed-contract.md](docs/update-feed-contract.md#catalog-fields-packagesummary-and-packageicon).

## v0.1.16

### Upgrading
Change `@v0.1.15` to `@v0.1.16` in your `uses:` lines. Nothing else changes:
the default toolchain stays gnustep-cli-new v0.1.8, stock.

### Fixed
- MSI smoke launch: reading the launcher's stderr could throw "being used by
  another process" when the app it started still held the file open, failing
  validation after the MSI was already built. The read now shares write
  access, and a diagnostics read never fails the run.

## v0.1.15

### Upgrading
Change `@v0.1.14` to `@v0.1.15` in your `uses:` lines. The default toolchain
stays gnustep-cli-new v0.1.8, and the default `toolchain-variant` is `stock`,
so an app that changes nothing else builds as before. Then:

- **Patched GNUstep libraries are opt-in.** `toolchain-variant: patched` lays
  gnustep-cli-new's patch layer: on Windows (MSI, gnustep-cli-new v0.1.9 or
  later) and Linux (AppImage, v0.1.10 or later; v0.1.14's layer carries 20
  fixes, among them the X11 window-type, shadow and rounded-corner series).
  Pin that gnustep-cli-new manifest and bootstrap too;
  [docs/gnustep-cli-new-integration.md](docs/gnustep-cli-new-integration.md#the-patched-windows-toolchain-toolchain-variant)
  shows both. With `patched`, AppImage validation fails if a stock copy of a
  patched library reaches the AppDir, so stage the toolchain's three
  libgnustep-gui copies, not links.
- **The WinUITheme template ref works.** If you copied
  `manifest-gnustep-gui.template.json`, change its `ref: v0.1.0` (a tag that
  doesn't exist) to `0.1.0-alpha13`.

### Added
- Reusable workflow (AppImage): `toolchain-variant: patched` works with
  gnustep-cli-new v0.1.10 or later, which publishes a Linux patch layer (the
  back bundle and three real copies of libgnustep-gui). The POSIX bootstrap
  gets `--variant patched`, and a new "Check Toolchain Variant (Linux)" step
  fails unless the root reports `patched`. When the toolchain is patched,
  AppImage validation fails if the AppDir holds a stock copy of a carried
  file, judged by the layer's `stock_sha256`. `patched` with an AppImage and
  a manifest older than v0.1.10, or with a DMG, fails before setup. A new
  repo-validation job builds the Linux sample on the patched v0.1.14
  toolchain.
- Reusable workflow (MSI): a `toolchain-variant` input, `stock` (the default)
  or `patched`. `patched` sets up gnustep-cli-new's Windows patch layer
  (v0.1.9 or later: 18 carried GNUstep fixes in four rebuilt files) with the
  bootstrap's `--variant patched`. Then it checks the toolchain reports
  `patched`, and logs the layer's patches. `patched` fails before setup on
  AppImage and DMG, or with a pre-v0.1.9 manifest. An `msys2-package-urls`
  package that would replace a carried file is refused. The versions line and
  the provenance `gnustepVersions` record the variant. The default pin stays
  v0.1.8, so `patched` also needs the v0.1.9 manifest and bootstrap pinned;
  [docs/gnustep-cli-new-integration.md](docs/gnustep-cli-new-integration.md#the-patched-windows-toolchain-toolchain-variant)
  shows how. A new Windows CI job builds and smoke-tests the GUI sample on the
  patched toolchain.

### Fixed
- The WinUITheme example (`examples/downstream/manifest-gnustep-gui.template.json`,
  `docs/consumer-setup.md`, `docs/manifest.md`) pinned `ref: v0.1.0`, a tag
  plugins-themes-winuitheme doesn't have, so a copied template failed to fetch
  the theme. It now pins `0.1.0-alpha13` (72f2a10, the commit Workforce's MSI
  uses).

## v0.1.14

### Upgrading
Change `@v0.1.13` to `@v0.1.14` in your `uses:` lines. The default toolchain
stays gnustep-cli-new v0.1.8. Then:

- **Windows libraries you list bring their dependencies.** A CLANG64 package
  under `hostDependencies.windows.msys2Packages` now brings in the CLANG64
  packages it depends on, unless the toolchain already carries them. The
  package log names each one it adds ("needed by ..."). If you listed a
  library's dependencies by hand to make v0.1.13 work, you can drop them. Your
  MSI may now contain DLLs it didn't before, if the library needs them.
- **New warnings, no new failures.** A failed pipeline now explains itself on
  the run page. A mismatched gnustep-cli-new manifest and bootstrap pin now
  draws a warning before setup. Neither changes whether a build passes.

### Added
- Reusable workflow: a failed packaging pipeline now shows its cause on the run
  page. The newest pipeline log's error lines and last 40 lines go into the job
  summary, and compiler errors become file and line annotations. Before, the
  cause was only in the logs artifact.
- Reusable workflow (AppImage and MSI): a "Report GNUstep Toolchain Versions"
  step prints the toolchain's gnustep-base, gnustep-gui, gnustep-make and
  libobjc2 versions, and whether it was built from source or MSYS2 packages.
  The provenance sidecar records them under `gnustepVersions`.
  [docs/gnustep-cli-new-integration.md](docs/gnustep-cli-new-integration.md#what-each-toolchain-release-ships)
  has a table for v0.1.7 and v0.1.8. Both report base 1.31.1, but Linux is
  built from libs-base master, and Windows ships the 1.31.1 release headers.
- docs/private-libraries.md: a "Reading the warnings" section. It shows a real
  warning line from each installer's library check, says what it means and how
  to fix it, and names the setting that makes the check fail once it's clean.
- Reusable workflow (AppImage and MSI): warns before the bootstrap runs when
  `gnustep-cli-manifest-url` and `gnustep-cli-bootstrap-url` come from
  different gnustep-cli-new releases. For a `-dev` manifest, the warning says
  that setup will be refused. The docs now show a matched v0.1.7 pin with its
  digests.

### Changed
- MSI, reusable workflow: the CLANG64 packages listed under
  `hostDependencies.windows.msys2Packages` now bring their CLANG64
  dependencies with them when they are laid over the gnustep-cli-new
  toolchain, except any the toolchain already carries. Each one added is
  logged with the package that needs it. In v0.1.13 only the named packages
  were laid, so a library with its own dependencies needed each of them
  listed.

## v0.1.13

### Upgrading
Change `@v0.1.12` to `@v0.1.13` in your `uses:` lines. The default toolchain
stays gnustep-cli-new v0.1.8. Then:

- **Windows libraries you list now reach the build.** If you worked around the
  missing CLANG64 libraries (see Fixed) with `msys2-package-urls` or your own
  copy step, you can drop the workaround. A listed package that the toolchain
  already ships is left alone, so GNUstep keeps the copy it was built against.
- **Pinning only `gnustep-cli-manifest-url` doesn't pin the bootstrap.** The
  bootstrap script and its digests still follow the packager release. A pinned
  v0.1.7 manifest works with the v0.1.8 bootstrap. A pinned `v0.1.0-dev`
  manifest is refused by every bootstrap since v0.1.7, because its signature no
  longer verifies. Drop that input or pin a stable release.
  [docs/gnustep-cli-new-integration.md](docs/gnustep-cli-new-integration.md#pinning-only-the-manifest)
  has the tested pairs.

### Fixed
- MSI, reusable workflow: CLANG64 libraries listed under
  `hostDependencies.windows.msys2Packages` now reach the `gnustep-cli-new`
  toolchain. Before, they were installed only into the setup-msys2 shell. An app
  built with `gnustep build` runs in the toolchain's own MSYS2 runtime and
  couldn't find them: SpreadsheetApp stopped at "required packages were not
  found: vterm" with libvterm installed. Each named `mingw-w64-clang-x86_64-*`
  package (not its dependencies) is now laid over the toolchain after setup.

### Added
- The MSI package log now says which domain the packaged defaults go to, and
  why: "Packaged defaults are seeded into domain 'MarkdownViewer' (the app's
  process name; its Info plist has no CFBundleIdentifier)." The AppImage log
  already did. Before this, moving to v0.1.12 could change the domain without
  any trace in the MSI log; the domain was only visible in the launcher `.ini`
  inside the package.

## v0.1.12

### Upgrading
Change `@v0.1.11` to `@v0.1.12` in your `uses:` lines. Then:

- **The default toolchain is gnustep-cli-new v0.1.8 (was v0.1.7).** The
  reusable workflow's manifest and bootstrap URLs and both bootstrap digests
  move to v0.1.8. Its toolchains are rebuilt with no source changes, and its
  package index is the same as v0.1.7's (Arlen 0.3.2). It fixes upgrading an
  existing Windows install with `gnustep update`, and `gnustep doctor` no
  longer reports an upgraded install as needing repair. A caller that pins
  `gnustep-cli-manifest-url` or the bootstrap inputs keeps what it pins.
- **New library checks warn; they don't fail builds.** The DMG
  `library-references` check and the AppImage and MSI loader search-path checks
  (below) log a warning when a bundled library isn't where the app will look
  for it at launch. A build that passed before still passes. Read the warnings
  in the package log, then set `requireBundledDependencies` (DMG) or
  `requireLoaderSearchPath` (AppImage, MSI) under the backend's `validation`
  to make them fail. [docs/private-libraries.md](docs/private-libraries.md)
  says where each platform looks.
- **Packaged defaults may land in a different domain.** `packagedDefaults`
  and `appDomain.values` now go to the domain the app actually reads (its
  `CFBundleIdentifier`, else its executable name) instead of `package.id`
  (see Fixed). If an app's identifier differs from `package.id` and something
  relied on the old domain, set `appDomain.domain` to keep it.

### Added
- DMG validation: a `library-references` check. It reads every Mach-O file in
  the mounted app with `otool` and warns when a library it loads is neither in
  the system (`/usr/lib`, `/System`) nor inside the bundle through
  `@executable_path`, `@loader_path` or `@rpath`. An app's own dylib referenced
  by its build path loads on the build Mac, so the smoke launch passed, and
  failed everywhere else. `backends.dmg.validation.requireBundledDependencies`
  makes it fail instead of warn. A helper executable in the bundle is checked
  against its own run paths and folder, as dyld does, not the app's.
- AppImage validation: follow the dynamic loader's real search path (what is
  already loaded, RPATH, the generated `AppRun`'s `LD_LIBRARY_PATH`, RUNPATH
  with `$ORIGIN`) and warn when a bundled library is in the AppDir but off
  that path. The `ldd` pass searched every directory that holds an ELF file, so
  it passed a library the app couldn't load.
  `backends.appimage.validation.requireLoaderSearchPath` makes it fail.
- MSI packaging: warn when a DLL the app imports is in the install tree but
  not where Windows searches once the launcher starts it (the importing
  file's folder, the app's folder, the working directory, `launch.pathPrepend`
  or `runtime\bin`). The closure counted a DLL anywhere in the tree as
  present, so one under `Resources` packaged fine and the installed app didn't
  start. `backends.msi.validation.requireLoaderSearchPath` makes it fail.
- Docs: [docs/private-libraries.md](docs/private-libraries.md), on shipping an
  app's own shared libraries with each backend and what validation checks.

### Fixed
- AppImage smoke: a launch that fails with no `DISPLAY` or `WAYLAND_DISPLAY`
  now says so, and says whether `-RunSmoke` or the manifest's
  `validation.smoke.enabled` turned it on and how to run or skip it. Before,
  it ended with only the app's own error, after the AppImage was built.
- MSI runtime closure: a PE with no imports (a resource-only DLL) no longer
  stops packaging with "Cannot bind argument to parameter 'Name'".
- `packagedDefaults.defaultTheme` and `appDomain.values` are seeded into the
  defaults domain the app reads: its `CFBundleIdentifier`, or its executable's
  name when it has none, as gnustep-base does. They went to `package.id`,
  which an app reads only when its identifier is the same. Adwaita's
  ThemeDemo, which has no identifier, started in the default GNUstep theme
  though `Adwaita.theme` was bundled. `appDomain.domain` still overrides it,
  and `package.id` is the fallback when the staged app's plist can't be read.

## v0.1.11

### Upgrading
Change `@v0.1.10` to `@v0.1.11` in your `uses:` lines. Then:

- **The default toolchain is gnustep-cli-new v0.1.7 (was v0.1.5).** It fixes
  a Windows toolchain extraction timeout. Its toolchains are rebuilt from the
  same sources. A caller that sets its own `gnustep-cli-manifest-url` is
  unaffected; one that overrides only `gnustep-cli-bootstrap-url` must also
  set the matching `gnustep-cli-bootstrap-sha256` and
  `gnustep-cli-bootstrap-ps1-sha256`.
- **Launchers leave option values like `-Type text/plain` alone.** The value
  after a single-dash option is made absolute only when the folder it names
  exists in the caller's directory. A script that relied on the old rewrite of
  a value whose folder doesn't exist yet should create the folder or pass an
  absolute path.
- **MSI apps can bundle fonts** with `backends.msi.fonts.bundle`, the same
  entries as the AppImage's. See "How To: A Theme and Its Fonts in Both
  Installers" in `docs/theme-bundling.md`.

### Added
- MSI: `backends.msi.fonts.bundle`, the AppImage's font bundling for the MSI.
  It installs the fonts under `runtime\share\fonts`, ships their licenses
  in the notice report, and writes a relocatable `runtime\etc\fonts\fonts.conf`
  with a per-user cache. A staged `fonts.conf` is kept as `fonts.app.conf` and
  included first. A theme that asks for DejaVu Sans (Gumdrop, for one) gets it
  on Windows instead of gnustep-back's Tahoma fallback. MSIs without
  `fonts.bundle` are unchanged.
- DMG: `<artifact-base>.provenance.json`, as the AppImage and MSI already
  write. It hashes the final image and describes the signed app on the volume,
  with paths relative to the volume root. Each Mach-O file records the
  `LC_UUID` of every architecture (`machoUuids`, matching `dwarfdump --uuid`),
  read without otool. AppImage and MSI provenance is unchanged. `metadata.json`
  points at it under `artifacts.provenance`.
- MSI: provenance records each DLL's and EXE's CodeView PDB identity
  (`peCodeView`: GUID, age, PDB file name and symbol-server key), read without
  dumpbin. Only the PDB's file name is kept, never its build path. Files
  without a CodeView record, and AppImage provenance, are unchanged.
- AppImage: theme metadata for tools that can't run or mount the AppImage,
  such as a theme-settings configurator. When the payload has themes, the
  in-payload `gnustep-packager-theme-report.json` becomes `formatVersion` 2
  (every v1 field kept), and `<artifact-base>.themes.json` is written beside
  the AppImage, bound to it by sha256. It lists every bundled theme, including
  ones an app's own stage script copied in, with its identity, hashes and
  `ThemeSettings.plist` (inline up to 256 KiB). It also records where `GSTheme`
  comes from: the domain AppRun seeds against the domain the app reads, and
  each source's precedence. The packager doesn't upload it. Theme loading,
  AppRun and the seeding policy are unchanged. See
  `docs/appimage-theme-metadata.md`.
- CI: a `windows-tls-fresh-host` job (`workflow_dispatch`, or a push to that
  branch; not in default CI) checks that an installed MSI fetches https with
  the server's root removed from the Windows store, using gnustep-base's
  bundled CA list. It runs a control without the list, `GS_TLS_CA_FILE`, and
  ObjcMarkdown 0.2.6's older list, then restores the machine. Results are in
  `docs/windows-tls-fresh-host-check.md`. Every restore step runs even if
  another fails, a case that fails to start still cleans up, and only the
  job's own processes are ended; tests cover those paths.
- Docs: the AppImage's `GP_HOST_*` variables (the caller's environment, saved
  by `AppRun` since v0.1.9) are now a documented interface, in "AppImage: the
  Caller's Environment" in `docs/launch-contract.md`. It covers which variables
  are saved, set versus empty versus unset, relaunching, and how to restore the
  caller's environment for a child process. Behavior is unchanged; a new test
  checks what the app itself receives.

### Changed
- The reusable workflow's default gnustep-cli-new is v0.1.7 (was v0.1.5):
  the manifest and bootstrap URLs and both bootstrap digests. v0.1.7 fixes a
  Windows toolchain extraction timeout. A caller that pins its own
  `gnustep-cli-manifest-url` is unaffected. The examples and docs follow.

### Fixed
- AppImage and MSI launchers: an option value with a slash, such as
  `-Type text/plain`, is no longer turned into a path in the caller's
  directory. The value after a single-dash option is made absolute only when
  the folder it names exists there (`-GSLogFile logs/run.txt` with a `logs`
  folder). Reported by gnustep-themes.

## v0.1.10

### Upgrading
Change `@v0.1.9` to `@v0.1.10` in your `uses:` lines. Then:

- **The update dialog's View Changes button now works on Linux.** It needs no
  change in your app, only a rebuild with this release. Copies built before it
  still show "Unable to use Application or Service to open URL".
- **aarch64 AppImages.** Build on an aarch64 runner. gnustep-cli-new's arm64
  toolchain is Debian-only, so use `runs-on-appimage: '["ubuntu-24.04-arm"]'`
  and `container-appimage: debian:trixie`. Feeds with both architectures go
  through `scripts/merge-update-feeds.ps1`, x64 first.
- **A new packaging warning: no fonts.** An AppImage that bundles fontconfig
  or cairo but no font now warns. Set `backends.appimage.fonts.bundle`, or
  check the result with `appimage-clean-smoke-image: "ubuntu:24.04 fedora:42"`.
- **The default toolchain is gnustep-cli-new v0.1.5, whose gnustep-base
  verifies TLS hosts strictly.** An app that fetches https needs a CA bundle in
  the package, or `GS_TLS_CA_FILE`. Validation now warns when neither is there;
  see "Strict TLS" in `docs/gnustep-cli-new-integration.md`.

### Changed
- The default toolchain is gnustep-cli-new v0.1.5 (was v0.1.3): the reusable
  workflow's manifest and bootstrap defaults (with the new bootstrap digests),
  the repo's CI, the examples and the docs. Its gnustep-base verifies TLS hosts
  strictly, so an app that fetches https needs trusted authorities it can read:
  see "Strict TLS" in `docs/gnustep-cli-new-integration.md`. The arm64
  toolchain is still published for Debian only (ICU 76, glibc 2.41).

### Added
- AppImage and MSI validation warn when an app that fetches https has no CA
  bundle in the package and no `GS_TLS_CA_FILE`, `SSL_CERT_FILE` or `GSTLSCAFile`
  setting. `validation.fetchesHttps` declares whether an app does; it defaults
  to `updates.enabled`.
- Reusable workflow: `container-appimage` now works with a plain Debian or
  Ubuntu image, such as `debian:trixie` for aarch64 AppImages on
  `ubuntu-24.04-arm`. When the image has no PowerShell, a first step installs
  it with git, ICU and the AppImage tools, and apt runs without `sudo` as root.
  See "aarch64 (arm64) AppImages" in `docs/github-actions.md`.
- AppImage backend: aarch64 AppImages. `backends.appimage.architecture`
  (`x86_64` or `aarch64`, defaulting to the build host's) picks the
  appimagetool and runtime, `ARCH`, the `{arch}` token in the artifact, zsync
  and download names, and the update feed's platform (`linux-arm64`). Build an
  aarch64 AppImage on an aarch64 host; a mismatch stops packaging. The
  gnustep-cli-new arm64 toolchain (v0.1.3 to v0.1.5) is published for Debian
  only (ICU 76, glibc 2.41), so CI builds in a `debian:trixie` container on
  `ubuntu-24.04-arm`. The result needs at least the glibc it was built against.
- AppImage backend: packaging warns when the AppImage bundles libfontconfig or
  libcairo but no font file and no `backends.appimage.fonts.bundle`. On a host
  without DejaVu Sans, the font gnustep-back falls back to (Fedora, for one),
  such an app can draw no text, exit or crash. The warning points to
  `fonts.bundle` and to the `appimage-clean-smoke-image` check.

### Fixed
- Updater UI: an update prepared in an earlier session but not installed (the
  user chose Later on "Restart to Finish Updating") no longer leaves its
  download behind. At the next launch the app deletes it and its state, then
  checks the feed again as before, so the install is verified against the
  current feed.
- Updater UI on Linux: View Changes in the update dialog now opens the release
  notes in the desktop's browser with `xdg-open`. Every release before this one
  called `-[NSWorkspace openURL:]`, which in an AppImage finds no GNUstep
  application for the URL and shows "Unable to use Application or Service to
  open URL". In an AppImage built with v0.1.9 or later, `xdg-open` is the
  bundled wrapper, which runs the host's with the host's environment.
- Examples: the gnustep-apps and Adwaita theme-demo AppImages now start on hosts
  without DejaVu Sans (Fedora): their manifests bundle DejaVu Sans and Sans Mono
  through `backends.appimage.fonts.bundle`. The Adwaita stage script no longer
  needs a `packaging/ThemeDemo.png`: it makes one from GNUstep's own icon, and
  both stage scripts convert only the largest page of a multi-page TIFF icon.
  The example workflows also run the clean-host smoke on `ubuntu:24.04` and
  `fedora:42`.

## v0.1.9

### Upgrading
An app with `updates.enabled: true` needs a signing key before it can be built
with this release. Do these together, in the release that moves to it:

1. Make an Ed25519 key pair. Sparkle's `generate_keys` works, or
   `openssl genpkey -algorithm ed25519`. Keep the private seed as a secret of
   the release job only.
2. Put the base64 public key in `updates.publicEDKey`. Validation fails without
   one, and refuses the test key published in the docs.
3. In the release job, after packaging and before publishing the feed, give
   every asset an `edSignature` and a `versionSignature`. Use a signer checked
   against the test vector in `docs/update-feed-contract.md`; ObjcMarkdown's
   `sign-update-feed.py` with the versionSignature change is one.
4. Keep each asset's `platform`, which the packager writes. To publish several
   architectures in one feed, merge them with `scripts/merge-update-feeds.ps1`,
   which keeps x64 first.

What changes for users:
- Copies built with v0.1.8 or earlier keep updating as before: they ignore the
  new fields and take the first asset for their backend. So the first v0.1.9
  build reaches them through the old updater, as long as the x64 asset comes
  first.
- Copies built with this release refuse an update whose asset lacks either
  signature or doesn't match it, isn't newer than the installed version, or
  has no build for the machine. The update error says which.
- An app with updates turned on and no key can't be packaged with this release
  until it has one. Turning updates off (`updates.enabled: false`) needs no key.

Windows builds: nothing changes in the MSI backend, the reusable workflow, the
default profiles or the MSYS2 tool lookup since v0.1.7, and the gnustep-cli
pin stays v0.1.3. The packager runs no `patch` or `diff` itself. A build
script that does needs them installed: list `patch` and `diffutils` under
`hostDependencies.windows.msys2Packages`, which the reusable workflow installs
with `pacman -S --needed`.

### Changed
- The docs and `examples/downstream/` workflows pin `@v0.1.9`, and the
  downstream example manifests point `$schema` at the v0.1.9 schema.
- **Breaking:** updates now require an Ed25519 signature. A manifest with
  `updates.enabled: true` must set `updates.publicEDKey`, or validation fails.
  `gp-update-helper` refuses any update without a signing key or a valid
  `edSignature`, and always downloads and verifies AppImages itself instead of
  using `appimageupdatetool`. Each asset also needs `versionSignature`, which
  signs the package id, version, channel, platform and SHA-256 together. The
  helper refuses a release that isn't newer than the installed version, so a feed
  can't roll an app back to an older signed release, relabel the installed one,
  or offer one platform's file as another's. To adopt this release, add a key
  and sign your release assets (both signatures); see
  `docs/update-feed-contract.md`, which includes a test vector.

### Added
- `examples/downstream/gnustep-apps`: SystemPreferences and Terminal AppImage
  setups. Terminal comes from `gnustep/gap` at a fixed commit, since that repo
  has no tags: `build-app.sh` now takes a tag or a commit, and optionally the
  app's subdirectory.
- The test suite checks every example workflow that calls a reusable workflow:
  it may pass only inputs and secrets the workflow declares, must pass the
  required ones, and all examples must pin the same release.
- `scripts/merge-update-feeds.ps1` merges per-artifact update feeds into one
  feed for several architectures. It puts x64 assets first, and refuses
  duplicate backend and platform pairs.
- `launch.workingDirectory` accepts `{@callerDirectory}` on Linux: `AppRun`
  then starts the app in the directory it was launched from instead of a
  directory inside the AppImage, so the programs it starts (a terminal's
  shell, a file manager's apps) start there too. Other platforms refuse it;
  set it under `platformOverrides.linux.launch`.

### Fixed
- Examples: the gnustep-apps and Adwaita theme-demo setups now work on a
  gnustep-cli-new toolchain in the hosted workflow. Their stage scripts find
  `gdnc`, `gpbs`, `make_services` and `defaults` on PATH too, and stage the
  local domain's Library when GNUstep itself is installed there (gnustep-cli-new
  keeps only gnustep-make in the system domain). Their workflows start Xvfb for
  the smoke launch.
- Updater: a feed with assets for several architectures could install the
  wrong one, because the first asset whose backend matched was taken. The
  updater now takes the asset whose `platform` matches the running machine.
  An asset with no platform counts as x64 only. When the newest version has
  no build for the machine, the check says so instead of reporting the app
  as up to date.
- AppImage backend: opening a URL or file from an app no longer starts the
  host's browser or viewer with the bundled libraries. `AppRun` saves the
  caller's environment as `GP_HOST_*` before changing it, and a bundled
  `gp-bin/xdg-open` restores it, along with the caller's directory, before
  running the host's `xdg-open`.

## v0.1.8

### Changed
- The docs and `examples/downstream/` workflows pin `@v0.1.8`, and the
  downstream example manifests point `$schema` at the v0.1.8 schema.
- AppImage backend: the smoke launch refuses to run if `smoke.environment` points
  `GNUSTEP_HOME` at the real home or clears it.

### Added
- `scripts/run-gui-isolated.sh` runs a GUI app with a private display and
  session bus and a scratch directory bound over the real home.
- `examples/downstream/theme-demos`: examples that package the theme demo apps
  with the theme bundled through `themeInputs`: Adwaita as an AppImage and
  WinUITheme as an MSI.
- `examples/downstream/gnustep-apps`: example AppImage setups for Gorm,
  ProjectCenter and GWorkspace, built from upstream tags.
- The test suite now validates every manifest under `examples/` against the
  schema and the validator.

### Fixed
- Theme inputs: the default install command now names its install root in full.
  A manifest whose `bootstrapCommands` source `GNUstep.sh`, which unsets
  `GNUSTEP_HOME`, no longer sends the theme install to `/GNUstep`.
- Updater: automatic checks could stop west of UTC. gnustep-base reads a plist
  date back shifted by the zone's offset, so the stored last check time moved on
  every read and write of the defaults, into the future, where no check was due
  until real time passed it. It's now stored as seconds since 1970, under
  `lastCheckTime`, and a time in the future counts as due. The old
  `lastCheckDate` is ignored and removed, so one automatic check runs after
  updating.
- Updater: a second, identical update offer could appear over the download after
  a check by hand and Install Update. The pending launch check fired when the
  alert closed. Any check now cancels it.

## v0.1.7

### Changed
- The docs and `examples/downstream/` workflows pin `@v0.1.7`.

### Added
- AppImage backend: the launch-environment token `{@userRuntimeDir}` expands
  to a directory of the app's own for the user,
  `${XDG_RUNTIME_DIR:-/tmp}/gp-<package id>-<uid>`, which `AppRun` creates with
  mode 0700 and reuses at every launch (a symlink, or a directory the user
  doesn't own, gets a fresh `mktemp -d` one; a relaunch through `AppRun`
  keeps it). Setting `TMP` and `TEMP` to it under
  `platformOverrides.linux.launch.env` gives a GNUstep app message ports of
  its own, so it starts its bundled `gpbs` and `gdnc` instead of using a
  distribution GNUstep's. If no directory can be made, values that use the
  token are left unset. AppImage only: other backends leave it as written.
- DMG backend: `backends.dmg.extraVolumeFiles` copies stage-relative files or
  folders to the volume root next to the app, such as a note on opening an
  unsigned app. Reserved names (the app bundle, `Applications`, `.background`,
  `.DS_Store`) and duplicates are rejected, and validation checks that each
  file is on the mounted volume.
- DMG backend: `backends.dmg.checksumSidecar` writes `<artifact>.dmg.sha256`
  in `shasum -a 256 -c` format after signing and stapling. Validation checks
  that it matches the image.
- DMG backend: `backends.dmg.updates.appcast` writes a Sparkle appcast
  (`<artifact-base>.appcast.xml`) for the release. It signs the final image
  with Sparkle's `sign_update`, feeding the EdDSA key from an environment
  variable over stdin. Packaging skips the appcast, or fails when it is
  `required`, if there is no key or no `sign_update`. Validation checks the
  enclosure length against the image.
- AppImage backend: `backends.appimage.gnustepConfig.keyBindings` bundles key
  binding files under `<systemRoot>/Library/KeyBindings` and loads them after
  libs-gui's `DefaultKeyBindings` through `GSKeyBindingsFiles` in
  `GlobalDefaults.plist`. The new `CommandWordMoves` preset
  (`templates/keybindings/`) puts word and document moves on Command-arrow for
  apps that remap Ctrl to Command. It needs a libs-gui that handles the
  Command modifier in key bindings.

## v0.1.6

### Changed
- The docs and `examples/downstream/` workflows pin `@v0.1.6`.
- The reusable workflow, repo validation and the bootstrap smoke script default
  to the `gnustep-cli-new` v0.1.3 release: the manifest moves off the
  `v0.1.0-dev` pre-release, and the bootstrap script comes from the v0.1.3
  release assets instead of the `master` branch. The docs and
  `examples/downstream/` workflows name the same release.
- The bootstrap smoke no longer puts `C:\Windows\System32` first on `PATH`
  for the Windows bootstrap; the v0.1.3 `gnustep-bootstrap.ps1` picks the
  Windows `tar.exe` itself. A caller that overrides `gnustep-cli-bootstrap-url`
  with an older bootstrap should also pin the matching older packager release.

### Added
- The reusable workflow and the bootstrap smoke check the downloaded
  `gnustep-cli-new` bootstrap script against a SHA-256 digest before running
  it: `gnustep-cli-bootstrap-sha256` (`gnustep-bootstrap.sh`, AppImage) and
  `gnustep-cli-bootstrap-ps1-sha256` (`gnustep-bootstrap.ps1`, MSI), which
  default to the v0.1.3 scripts. A caller that overrides
  `gnustep-cli-bootstrap-url` must set the matching digests, or empty strings
  to skip the check.

## v0.1.5

### Changed
- The docs and `examples/downstream/` workflows pin `@v0.1.5`.

### Fixed
- AppImage: the desktop entry has `StartupWMClass`, so GNOME's dash,
  dash-to-dock and other docks match the running window to it and show the
  app's icon instead of a generic one. Integrators such as Gear Lever install
  the entry under a name of their own (`markdown_viewer.desktop`), which
  never matched the window class. It defaults to the launch entry's file
  name, a GNUstep app's window class; `backends.appimage.startupWMClass`
  overrides it.

## v0.1.4

### Changed
- The docs and `examples/downstream/` workflows pin `@v0.1.4`.

### Fixed
- Updater: the install-failed alert no longer ends with a doubled period, as in
  "...could not be copied next to the current one..". The failure reasons are
  already sentences, so the alert adds a period only when one is missing.

## v0.1.3

### Changed
- The reusable workflow's `runs-on-appimage` default is now `["ubuntu-24.04"]`
  instead of `["ubuntu-latest"]`. The build image sets an AppImage's glibc floor
  and must be one `gnustep-cli-new` publishes for, so GitHub moving
  `ubuntu-latest` to a new Ubuntu release no longer changes your AppImages
  silently. To build on a newer image, pass `runs-on-appimage` explicitly; see
  "AppImage Runner Image" in `docs/github-actions.md`. Repo CI's Linux job uses
  the same pinned image.
- The docs and `examples/downstream/` workflows pin `@v0.1.3`.

### Fixed
- AppImage and MSI launchers: the value after a single-dash option, such as the
  `YES` in GNUstep's `-NSDebugLog YES`, is no longer made absolute just because
  a file of that name exists in the caller's directory. It's still resolved
  when it contains a path separator (`-GSLogFile logs/run.txt`). `--long`
  options don't protect their value.

## v0.1.2

### Fixed
- AppImage: a relative path on the command line, such as
  `./MyApp.AppImage Pictures/x.png` run from `~`, now resolves against the
  caller's directory. Previously `AppRun` changed into `launch.workingDirectory`
  first, so the app looked for the file inside the bundle. Options, URLs and
  absolute paths pass through unchanged, and the app still runs in
  `launch.workingDirectory`. (fixes #63)
- MSI: the same fix for the Windows launcher. `MyApp.exe docs\notes.md` from a
  prompt now opens the caller's `docs\notes.md` instead of looking inside the
  install folder. Arguments starting with `-` or `/`, URLs, and rooted or drive
  paths pass through unchanged. (#63)

### Changed
- `docs/release-gate.md`: the hosted Windows MSI gate is now recorded as
  passing. The `gnustep-cli-new` MSYS2 CLANG64 selector blocker no longer
  reproduces, and the gate stays fail-closed. (#62)
- The docs and `examples/downstream/` workflows pin `@v0.1.2`.

### Upgrading
Change `@v0.1.1` to `@v0.1.2` in your `uses:` line. Nothing else changes for
callers. Command-line launches with relative paths now open the caller's file;
launches from file managers, Explorer, Open with and shortcuts behave as
before.

## v0.1.1

### Changed
- The reusable workflow `package-gnustep-app.yml` now checks out its own
  commit (`job.workflow_repository` at `job.workflow_sha`) when
  `packager-repository` and `packager-ref` are left empty. Callers no longer
  need to pass them; they remain optional overrides for testing packager
  changes from another repository or ref, and are still required on GitHub
  Enterprise Server. (#57)
- The docs and `examples/downstream/` workflows pin `@v0.1.1` and no longer
  pass the two packager inputs.

### Fixed
- GPUpdaterUI: the "Installing Update" progress label is no longer bezeled,
  which drew it inside a faint text-field outline under WinUITheme. (#58,
  fixes #45)
- AppImage smoke validation no longer fails with "You cannot call a method on
  a null-valued expression" when a GNUstep alert panel is already on screen
  before the launch. (#59)

### Added
- AppImage packaging logs a warning when the AppDir bundles `libgnustep-gui`
  but `<gnustepConfig.systemRoot>/Tools` lacks `gdnc`, `gpbs` or
  `make_services`, which gnustep-gui starts on demand. (#60, closes #25)

### Upgrading
Change `@v0.1.0` to `@v0.1.1` in your `uses:` line. You can then drop
`packager-repository` and `packager-ref`. Callers that stay on `@v0.1.0` must
keep passing both.

## v0.1.0

First tagged release: Windows MSI, Linux AppImage and macOS DMG backends, the
reusable `package-gnustep-app.yml` workflow, release sidecars, and the
Objective-C updater.
