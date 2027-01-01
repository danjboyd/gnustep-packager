# Manifest

## Purpose
The package manifest tells `gnustep-packager`:
- what the app is
- how the consumer repo builds and stages it
- what staged layout the backend should expect
- how the app should be launched
- which backends are enabled

## Top-Level Sections
- `schemaVersion`
- `profiles`
- `package`
- `pipeline`
- `payload`
- `launch`
- `packagedDefaults`
- `themeInputs`
- `outputs`
- `hostDependencies`
- `validation`
- `updates`
- `integrations`
- `compliance`
- `platformOverrides`
- `backends`

## `profiles`
Optional built-in defaults layers for common consumer shapes.

Current built-in profiles:
- `gnustep-gui`
- `gnustep-document-viewer`
- `gnustep-cmark`

## `package`
Shared identity and display metadata.

Important fields:
- `id`
- `name`
- `version`
- `manufacturer`

Optional catalog fields:
- `summary`: one line about the app. AppImage metadata uses it, and the update
  feed carries it.
- `icon`: the app's PNG icon, relative to the stage root, 256x256 or larger.
  It's copied beside each MSI and AppImage as `<artifact-base>.icon.png` and
  linked from the update feed's `package.icon`. Without it, a PNG
  `backends.appimage.iconRelativePath` (or `backends.msi.iconRelativePath`) is
  used. See [update-feed-contract.md](update-feed-contract.md#catalog-fields-packagesummary-and-packageicon).

## `pipeline`
Commands that run in the consumer repo.

Important fields:
- `workingDirectory`
- `shell.kind`
- `shell.bootstrapCommands`
- `shell.environment`
- `build.command`
- `stage.command`
- `stage.outputRoot`

The build and stage commands run in `workingDirectory`. `stage.outputRoot`,
`payload.stageRoot` and the `outputs` paths are relative to the manifest's own
folder instead. With the manifest in `packaging/`, write `../dist/stage`, not
`dist/stage`, for a folder at the top of the repo.

Current `shell.kind` values used by the reference fixtures:
- `pwsh`
- `bash`

The build and stage commands get the package version in their environment, so
they can write it into the app (its `Info-gnustep.plist`, an About panel):

- `GP_PACKAGE_VERSION`: the effective version, the override when there is one,
  else `package.version`
- `GP_PACKAGE_VERSION_OVERRIDE`: the override in effect (`-PackageVersion`, the
  reusable workflow's `package-version`, or the caller's
  `GP_PACKAGE_VERSION_OVERRIDE`), and unset without one

`shell.environment` is applied inside the shell, after these.

## `payload`
Describes the staged layout.

Important fields:
- `layoutVersion`
- `stageRoot`
- `appRoot`
- `runtimeRoot`
- `metadataRoot`: where notices, icons and reports go
- `runtimeSeedPaths`: runtime files the MSI backend also follows for DLLs, for
  tools or bundles the app loads by itself. See
  [msi-runtime-policy.md](msi-runtime-policy.md#dependency-closure).

## `launch`
Describes how the packaged app starts from the staged payload.

Important fields:
- `entryRelativePath`
- `workingDirectory`: a stage-relative directory the app starts in, or
  `{@callerDirectory}` to start it in the directory it was launched from. Use
  that for an app whose children should start where the user is, such as a
  terminal or a file manager. `{@callerDirectory}` is Linux (AppImage) only:
  set it under `platformOverrides.linux.launch.workingDirectory`, and keep a
  package directory in `launch.workingDirectory` for Windows and macOS.
- `pathPrepend`: folders put in front of `PATH`. The first one listed is
  searched first, on Windows (MSI) and Linux (AppImage). See
  [MSI search order change](msi-launcher-design.md#path-order).
- `resourceRoots`
- `env`

`launch.env` entries may be either:
- a plain string, which means `policy: override`
- an object with `value` plus optional `policy` (and `hostDefault` with
  `prepend`)

Current launch environment policies:
- `override`
  Always set the variable in the generated launcher.
- `ifUnset`
  Set the variable only when the user has not already defined it.
- `prepend`
  Put the value in front of the variable's current value (see
  `docs/launch-contract.md`), keeping the host's search-path entries.

## `outputs`
Declares shared output roots for logs, packages, temporary files, and validation
artifacts.

Important fields:
- `root`
- `packageRoot`
- `logRoot`
- `tempRoot`
- `validationRoot`

## `packagedDefaults`
Declares semantic defaults that the packager should realize into generated
launch/runtime artifacts and later validate against packaged results.

Current fields:
- `defaultTheme`
- `appDomain`

`packagedDefaults.defaultTheme` currently realizes a `GSTheme` launch default
with `policy: ifUnset` when the manifest does not already declare one. On
Windows MSI and Linux AppImage, it also seeds `GSTheme` into the packaged app's
defaults domain (see `appDomain.domain` below) on first launch so the requested theme becomes an effective
user default without requiring a generic global-domain write. If the manifest
also sets `launch.env.GSTheme`, the values must match.

`packagedDefaults.appDomain` declares first-run app-domain defaults for the
packaged app. Current shape:

- `domain`
  Optional explicit defaults domain. When omitted, the packager uses the
  domain the staged app reads, as gnustep-base names it: the app's
  `CFBundleIdentifier` from `Resources/Info-gnustep.plist` (or `Info.plist`),
  or the executable's name when the plist has no identifier. It falls back to
  `package.id` only when the staged app or its plist can't be read. The
  AppImage package log names the domain and why it was chosen.
  Set `domain` when `launch.entryRelativePath` is a script that starts the app:
  the packager looks at the script, so it can name the domain after the script
  and the app never sees the defaults, including `defaultTheme`. Use the app's
  own `CFBundleIdentifier`, or its executable's name if it has none.
- `values`
  Required object of scalar defaults to seed only when the key is absent.
  Supported value types are string, boolean, integer, and number.

Current boundary:
- generic app-domain seeding is currently implemented for Windows MSI and Linux
  AppImage
- generic GNUstep global-domain seeding is not supported
- `GSTheme` is still a narrow semantic under `packagedDefaults.defaultTheme`,
  not a generic `appDomain.values` key

## `themeInputs`
Declares packaging-time GNUstep theme sources that the packager should
provision into the staged runtime before validation and backend packaging.

Important fields:
- `name`
  GNUstep theme name, such as `WinUITheme`.
- `repo`
  Git URL for the theme source. Either `repo` or `workspacePath` is required.
- `ref`
  Branch, tag, or commit to check out. Release builds should use a tag or
  commit and record the resolved commit in package logs.
- `platforms`
  Platform or backend filter. Current values are `windows`, `linux`, `msi`,
  and `appimage`.
- `required`
  When `true`, provisioning failures stop packaging. Optional themes warn and
  continue.
- `default`
  Marks the preferred packaged default theme for the input's platforms. If
  `packagedDefaults.defaultTheme` is absent and exactly one default theme input
  is for the target platform, the packager derives
  `packagedDefaults.defaultTheme` from it, so a Windows theme and a Linux theme
  can each be the default on their own platform. If both are present for the
  same platform, they must match.

  Inputs not marked default are still built and installed beside the default
  one, so an app can bundle extra themes for its users to pick (Workforce's
  Gumdrop next to Adwaita and WinUITheme). Each required one gets its own
  `bundled-theme` contract check, and the theme report and AppImage
  `.themes.json` list it with `default: false`.

  A `packagedDefaults.defaultTheme` that names a theme input applies only on
  that input's platforms: an MSI-only `WinUITheme` is not seeded as the
  AppImage's default. The target platform is `-Platform`, else the requested
  backend's platform, else the host's.
- `workspacePath`
  Optional local checkout override for developer workflows.
- `licenses`
  Optional licence files to ship with the theme: an array of objects with
  `file` (required: a path inside the theme's source checkout), `name` and
  `license` (an expression such as `LGPL-2.1-or-later`). Provisioning copies
  each file to `<payload.metadataRoot>/licenses/themes/<name>/<file name>`, and
  fails a required theme (or warns for an optional one) when a file is
  missing. The MSI and AppImage list each one in `THIRD-PARTY-NOTICES.txt`,
  only for the backends the theme input applies to, and fail when the file
  isn't in the payload. `name` defaults to `<theme> theme`, or
  `<theme> theme (<file name>)` when the theme lists several files. Two files
  with the same file name are refused. For example, Adwaita:
  `"licenses": [{"file": "COPYING.LIB", "license": "LGPL-2.1-or-later"},
  {"file": "THIRD-PARTY-NOTICES", "name": "Adwaita theme images"}]`.
- `sourceSubdirectory`
  Optional directory inside the source (`repo` checkout or `workspacePath`)
  where the build runs, for a repository that holds several themes. funthemes
  builds Gumdrop with `"sourceSubdirectory": "Themes/Gumdrop"`. Its makefile
  can still reach `../../Shared`, because the whole repository is checked out.
  The path is relative and can't contain `..`. The packager looks for the
  built `<name>.theme` there and in the install root. Changing it makes the
  next run rebuild the theme rather than reuse the last one.
- `build`
  Optional command, install command, and environment overrides for advanced
  theme builds.

Example:

```json
{
  "themeInputs": [
    {
      "name": "WinUITheme",
      "repo": "https://github.com/danjboyd/plugins-themes-winuitheme.git",
      "ref": "0.1.0-alpha13",
      "platforms": ["windows"],
      "required": true,
      "default": true
    }
  ],
  "packagedDefaults": {
    "defaultTheme": "WinUITheme"
  }
}
```

The first realization path targets Windows/MSYS2 `CLANG64` plus the managed
`gnustep-cli-new` toolchain. Theme provisioning runs after the app's stage
command and before shared validation and backend packaging. Generated source
checkouts, temporary install roots, and logs belong under declared `outputs`
roots. Successful provisioning writes
`metadata/gnustep-packager-theme-report.json` into the staged payload with
source/ref, resolved commit when available, staged path, executable, info plist,
and resource inventory details. On AppImage, the copy inside the AppImage is
extended to `formatVersion` 2 and a `.themes.json` sidecar is written beside
it; see `docs/appimage-theme-metadata.md`. When that report is current for the active
theme inputs, later package commands reuse the staged theme payload instead of
building the same theme a second time.

On Linux (the AppImage backend), theme inputs build with the GNUstep toolchain
on `PATH` (a `gnustep-cli-new` install, or `/usr/GNUstep`) in the pipeline's
shell; `GNUSTEP_MAKEFILES` comes from `gnustep-config` when it isn't set. The
built theme is staged in `<gnustepConfig.systemRoot>/Library/Themes` when
`backends.appimage.gnustepConfig.systemRoot` is set (the system domain of the
AppImage's own `GNUstep.conf`), and in `runtime/lib/GNUstep/Themes` otherwise.

The default install command passes `GNUSTEP_HOME` to `make` on the command
line: gnustep-make sets `GNUSTEP_HOME = $(HOME)` in its own configuration, so
an exported `GNUSTEP_HOME` alone would install the theme into the build user's
real `~/GNUstep/Library/Themes`, where it would later shadow the bundled copy
of any app on that machine. A custom `build.installCommand` should do the same.
The default command writes the path out in full because `GNUstep.sh` unsets
`GNUSTEP_HOME`, so a `bootstrapCommands` entry that sources it can't redirect the
install. A custom command that reads `$GNUSTEP_HOME` needs to allow for that.

## `hostDependencies`
Declares app-specific host/build prerequisites that the shared tooling may
verify or install before build and packaging steps begin.

Important fields:
- `windows.msys2Packages`
- `linux.aptPackages`

These declarations are for host-side package managers and build prerequisites,
not for staged runtime payload contents under `app/`, `runtime/`, or
`metadata/`.

Shared dependency sets may also come from manifest `profiles`. For example,
`gnustep-cmark` layers in the common cmark host packages for both the Windows
MSYS2 and Linux apt provider paths without changing the `hostDependencies`
shape.

## `validation`
Declares shared smoke validation behavior that is backend-neutral.

Important fields:
- `smoke.enabled`: launch the packaged app during validation, even without
  `-RunSmoke`. It is `true` by default. For how an AppImage launch keeps off
  your screen, see [`backends.appimage`](#backendsappimage)
- `smoke.kind`
- `smoke.requiredPaths`
- `smoke.timeoutSeconds`
- `smoke.stayAliveSeconds`: how long the packaged app must keep running
  after a backend's smoke launch first sees it (default 5). An app that
  throws while initialising is briefly running first.
- `logs.retainOnSuccess`
- `fetchesHttps`: whether the app fetches https through GNUstep. It defaults to
  `updates.enabled`. For such an app, AppImage and MSI validation warn when the
  package has no `GSTLS/ca-certificates.crt` from gnustep-base and no
  `GS_TLS_CA_FILE`, `SSL_CERT_FILE` or `GSTLSCAFile` setting. Strict TLS
  (gnustep-cli v0.1.5) refuses connections when no trusted authorities can be
  read. It's a warning because the target's system store may be enough.
- `packageContract.requiredContent`
- `packageContract.requiredPaths`
- `packageContract.forbiddenFiles`
- `packageContract.maxPayloadBytes`
- `installedResult.requiredContent`
- `installedResult.requiredPaths`
- `installedResult.forbiddenFiles`
- `installedResult.maxPayloadBytes`

Each backend also takes `backends.<backend>.validation.maxArtifactBytes`, a
size budget for its artifact. See
[validation-contract.md](validation-contract.md#payload-limits).

Shared validation still centers on staged-layout checks, but the manifest can
now also declare semantic package contracts and installed-result assertions.

Current semantic contract kinds:
- `notice-report`
- `update-runtime-config`
- `default-theme`
- `bundled-theme`
- `theme-resource`
- `metadata-file`
- `updater-helper`

`requiredPaths` remains the low-level escape hatch for backend-specific or
unusual packaged results that are easier to assert as concrete paths.

`default-theme` and `bundled-theme` intentionally cover different invariants:
- `default-theme`
  Confirms the generated launcher preserves the declared default theme
  behavior.
- `bundled-theme`
  Confirms the named GNUstep theme payload is actually present in stage,
  packaged output, and installed or extracted results across the supported
  runtime theme roots:
  `runtime/System/Library/Themes/<Theme>.theme`,
  `runtime/lib/GNUstep/Themes/<Theme>.theme`, and
  `runtime/share/GNUstep/Themes/<Theme>.theme`.
- `theme-resource`
  Confirms a named file inside a bundled theme exists. This is an optional
  app-specific assertion; ordinary theme resources are covered by structural
  bundled-theme validation and do not need to be listed one by one.

## `updates`
Declares shared release-discovery settings for packaged apps.

Important fields:
- `enabled`
- `provider`
- `channel`
- `feedUrl`
- `minimumCheckIntervalHours`
- `startupDelaySeconds`
- `publicEDKey` (base64 Ed25519 public key, required when `enabled` is true;
  update payloads must be signed, see
  [update-feed-contract.md](update-feed-contract.md))
- `github.owner`
- `github.repo`
- `github.tagPattern`
- `github.releaseNotesUrlPattern`
- `static.assetBaseUrl` and `static.releaseNotesUrlPattern`

Provider values:
- `github-release-feed` (default)
- `static-https-feed`: files on your own HTTPS server, see
  [update-feed-contract.md](update-feed-contract.md#self-hosted-updates)

When `updates.enabled` is `true`, each enabled backend must resolve a feed URL
either from `updates.feedUrl` or from its backend-specific override.

## `integrations`
Logical desktop integrations that backends may map differently.

Examples:
- shortcut names
- menu categories
- file associations: `fileAssociations: [{"kind": "extension", "value": ".md",
  "description": "Markdown document"}]`. `kind` is `extension` or `mime`. See
  [the MSI backend](../backends/msi/README.md) and
  [appimage-metadata-mapping.md](appimage-metadata-mapping.md).
- URL schemes: `urlSchemes: [{"scheme": "myapp", "description": "MyApp link"}]`
  makes the app open `myapp:` links. The app gets the whole URL as a launch
  argument, which gnustep-gui treats as a file to open: the app's delegate must
  implement `application:openFiles:` or `application:openFile:` and recognise
  the URL there, or the app starts with an error alert (the URL isn't a file).
  Any web page or program can send one, so treat it as untrusted
  input. Schemes of the system or of browsers (`http`, `file`, `mailto`) are
  refused. The MSI registers the scheme for its install scope, replacing
  another app's registration of the same scheme, and uninstall removes it. The
  AppImage declares it in its desktop entry, which takes effect once the
  AppImage is integrated into the desktop. DMGs and the portable ZIP don't
  register schemes.

## `compliance`
Optional runtime notice metadata for packaged payload contents.

Important fields:
- `runtimeNotices[].name`
- `runtimeNotices[].version`
- `runtimeNotices[].license`
- `runtimeNotices[].source`
- `runtimeNotices[].homepage`
- `runtimeNotices[].stageRelativePath`
- `runtimeNotices[].libraries`
- `requireLicenseTexts`: fail an MSI or AppImage build when a packaged library
  has no licence text, instead of warning. Default: `false`. See
  [compliance-notices.md](compliance-notices.md#runtime-library-licences).

## `backends`
Backend-specific toggles and settings.

Current backends:
- `msi`
- `appimage`
- `dmg`

### `backends.msi`
Important fields:
- `upgradeCode`
- `installScope` (`perUser` or `perMachine`). A `perUser` MSI refuses a new
  install run with `ALLUSERS=1`, which would put its shortcut in the all-users
  Start menu while the app stays in one user's LocalAppData; build a
  `perMachine` MSI for machine-wide installs.
- `productName`
- `shortcutName`
- `installDirectoryName`
- `launcherFileName`
- `iconRelativePath`
- `artifactNamePattern`
- `portableArtifactNamePattern`
- `fallbackRuntimeRoot`
- `runtimeSearchRoots`
- `unresolvedDependencyPolicy`
- `ignoredRuntimeDependencies`
- `validation.maxArtifactBytes`
- `validation.requireLoaderSearchPath`
- `validation.requireToolchainLibraries`: fail packaging when a GNUstep
  runtime library in the install tree isn't the toolchain's (default: warn);
  see [msi-runtime-policy.md](msi-runtime-policy.md#dependency-closure)
- `wix.version`
- `wix.downloadUrl`
- `wix.sha256`: the SHA-256 the WiX zip must have; a different download is
  deleted and the build stops. The packager knows it for the default
  `downloadUrl`. Set it with a `downloadUrl` of your own, whose download is
  otherwise not checked, only noted in the log.
- `wix.toolRoot`
- `wix.skipValidation`
- `wix.suppressedIces`
- `signing.enabled`
- `signing.toolPath`
- `signing.timestampUrl`
- `signing.certificateSha1`
- `signing.description`
- `signing.additionalArguments`
- `updates.feedUrl`
- `fonts.bundle`

MSI bundled fonts (`fonts.bundle`) take the same entries as the AppImage's
(below). The fonts go under `<runtimeRoot>\share\fonts\<name>\`, the
licenses under `<metadataRoot>\licenses\fonts\`, and the notice report lists
them. The backend writes `<runtimeRoot>\etc\fonts\fonts.conf`, where the
launcher points `FONTCONFIG_FILE` and `FONTCONFIG_PATH`. If the stage already
has one (an MSYS2 `fonts.conf`, for example), it is kept as `fonts.app.conf`
and included first, so its directories and rules still apply; otherwise the
generated file lists `WINDOWSFONTDIR`. It then adds the bundled directory,
relative to the file so it works wherever the MSI installs, and puts the
cache under `LOCAL_APPDATA_FONTCONFIG_CACHE` because the install directory
isn't writable. This is for a `gnustep-back` built with cairo and fontconfig,
as MSYS2's is: a `winlib` (GDI) backend doesn't read fontconfig. A theme
that carries its fonts, registers them and re-lists them doesn't need this;
see `docs/theme-bundling.md`, "Fonts Inside the Theme". Packaging
fails if the stage already has an `etc\fonts\fonts.app.conf`.

### `backends.appimage`
Important fields:
- `architecture`: `x86_64` or `aarch64`, the CPU the AppImage is for. It
  defaults to the build host's. appimagetool and the AppImage runtime run only
  on their own architecture, so an aarch64 AppImage is built on an aarch64 host
  (in GitHub Actions, `runs-on-appimage: '["ubuntu-24.04-arm"]'`); a mismatch
  stops packaging. It sets the `{arch}` token in `artifactNamePattern`,
  `updates.zsyncArtifactNamePattern` and `downloadUrl` (all default to names
  with `{arch}`), and the update feed's platform (`linux-x64` or `linux-arm64`).
- `appDirName`
- `desktopEntryName`
- `startupWMClass`
- `iconRelativePath`
- `updates.feedUrl`
- `updates.embedUpdateInformation`
- `updates.updateInformation`
- `updates.releaseSelector`
- `updates.zsyncArtifactNamePattern`
- `artifactNamePattern`
- `toolRoot`
- `downloadUrl`
- `skipAppStreamValidation`
- `gnustepConfig.systemRoot`
- `gnustepConfig.userLibrary`
- `gnustepConfig.globalDefaults`
- `gnustepConfig.defaultTheme.name`
- `gnustepConfig.defaultTheme.desktops`
- `gnustepConfig.defaultTheme.defaults`
- `fonts.bundle`
- `validation.runtimeClosure`
- `validation.allowedSystemLibraries`
- `validation.allowedExternalRunpaths`
- `validation.requireLoaderSearchPath`
- `validation.maxArtifactBytes`
- `smoke.mode`
- `smoke.arguments`
- `smoke.environment`
- `smoke.documentStageRelativePath`
- `smoke.startupSeconds`
- `smoke.allowStartupAlert`

When `backends.appimage.enabled` is `true`, `iconRelativePath` must point to a
staged `.png` asset.

`startupWMClass` is written to the desktop entry as `StartupWMClass`, which
docks use to match the running window to the entry (its icon and name). It
defaults to the file name of `launch.entryRelativePath`, the window class a
GNUstep app sets; set it when the process takes another name.

Supported AppImage smoke modes:

- `launch-only`
  Launch the packaged app and treat a clean exit or a still-running process
  after the startup window as success.
- `open-file`
  Launch the packaged app with a staged sample document path appended after any
  configured smoke arguments.
- `custom-arguments`
  Launch the packaged app with manifest-defined smoke arguments.
- `marker-file`
  Launch the packaged app with a marker-file compatibility argument and the
  same path exported as `GP_APPIMAGE_SMOKE_MARKER_PATH`.

Every AppImage smoke launch starts from a clean environment (`env -i`):
`PATH=/usr/bin:/bin`, a fresh `HOME`, XDG and temporary directories under
the validation output, and no session bus. `smoke.environment` is added on
top. The display depends on what asked for the launch:

- `-RunSmoke`: the app opens on your display (`DISPLAY` and `XAUTHORITY`, or
  `WAYLAND_DISPLAY` when there is no `DISPLAY`). To keep it off your screen, run
  the command under `xvfb-run` or `scripts/run-gui-isolated.sh`.
- Only `validation.smoke.enabled`: the app never opens on your display. It gets
  a private one, which needs `Xvfb` and `xauth` (Debian packages `xvfb` and
  `xauth`). Without them, the launch is skipped if you have a display: a warning
  says so, and the result's `SmokeOutcome` is `skipped-no-private-display`. If
  you have none, as on a build server, the app is launched with no display.
  Display variables and `XDG_RUNTIME_DIR` in `smoke.environment` are ignored.

So the app can't use a GNUstep tool, services cache or defaults from the build
machine. The smoke launch fails when the app's output shows a missing runtime
component or an exception (for example `Unable to find the make_services
tool`, an uncaught exception, `error while loading shared libraries`), even
if the app keeps running. When it is still running after `startupSeconds`
and an X display and `xwininfo` are available, it also fails if the app has
a GNUstep alert panel on screen: an uncaught exception shows a modal
"Critical Error" panel and logs nothing. Set `smoke.allowStartupAlert` to
`true` for an app that shows an alert at launch on purpose.

AppImage GNUstep configuration (`gnustepConfig`):

- `systemRoot`
  Stage-relative path of a bundled GNUstep-layout tree (`Library/`, `Tools/`,
  as copied from a `/usr/GNUstep/System` install), for example
  `runtime/System`. The backend writes a `GNUstep.conf` whose paths are
  relative to the file (gnustep-base resolves `./` and `../` against the
  config file's directory), and `AppRun` exports `GNUSTEP_CONFIG_FILE` to it.
  Without it, the bundled gnustep-base reads the config file it was built
  with, so it looks for its backend bundle, `gdnc`, `gpbs` and themes under
  the build host's prefix: the AppImage then starts only on hosts that have
  GNUstep installed there. Packaging logs a warning when the staged runtime
  has a `System/Library` tree and `systemRoot` is unset. A `GNUSTEP_CONFIG_FILE`
  in `launch.env` still takes precedence. When the AppDir bundles
  `libgnustep-gui`, packaging also logs a warning for each of `gdnc`, `gpbs`
  and `make_services` missing from `<systemRoot>/Tools`: gnustep-gui starts
  them on demand (`make_services` on a first launch), so a missing one only
  fails on hosts without GNUstep installed.
- `userLibrary`
  `app` (the default) or `host`. With `app`, the generated `GNUstep.conf` sets
  `GNUSTEP_USER_DIR_LIBRARY` to `GNUstep/Library/AppImage/<package.id>` under
  the user's home, so the AppImage doesn't search `~/GNUstep/Library`. Themes
  and bundles there are built against the host's GNUstep and fail to load in
  the bundled runtime. For example, a user's own `Adwaita.theme` stops the
  bundled one being used, and the app falls back to the default theme. The
  user's defaults are kept in `GNUSTEP_USER_DEFAULTS_DIR` and aren't affected.
  The user-domain Application Support, Caches and Services directories move
  with the Library, so set `host` for an app that keeps files in the host's
  `~/GNUstep/Library`.
- `globalDefaults`
  Defaults written to `GlobalDefaults.plist` next to the generated
  `GNUstep.conf`, for example `GSFirstCommandKey: "Control_L"` (Ctrl as the
  Command key) or `NSMenuInterfaceStyle`. They rank below the user's own
  defaults, so a user's setting still wins, and nothing is written to the
  user's defaults database.
- `keyBindings`
  Key binding files to bundle, each `{ "preset": "<Name>" }` (a template from
  this repo's `templates/keybindings/`) or `{ "file": "<path>" }` (relative to
  the manifest), with an optional `name`. Each is copied to
  `<systemRoot>/Library/KeyBindings/<name>.dict`, and `GlobalDefaults.plist`
  gets `GSKeyBindingsFiles = ("DefaultKeyBindings", "<name>", ...)`, so
  libs-gui loads its stock bindings first and these on top. The name
  `DefaultKeyBindings` is refused because it would replace the stock file, and
  so is setting `GSKeyBindingsFiles` in `globalDefaults` at the same time. A
  user's own `GSKeyBindingsFiles` default still wins.

  The `CommandWordMoves` preset is for apps that remap Ctrl to Command
  (`GSFirstCommandKey: "Control_L"`). It puts word moves on Command-Left/Right
  (with Shift to extend the selection), document start and end on
  Command-Home/End, and word deletes on Command-Backspace/Delete. Under that
  remap the stock word moves sit on Alternate-arrow, which is Super, and the
  desktop usually takes it. It needs a libs-gui that parses and matches the
  Command modifier in key bindings. Older libs-gui logs
  `unknown modifier 'Command' ignored` for each entry and skips it.
- `defaultTheme.name`
  A theme bundled under `<systemRoot>/Library/Themes/<name>.theme` to use as
  the default `GSTheme`, through the same `GlobalDefaults.plist`.
- `defaultTheme.desktops`
  `XDG_CURRENT_DESKTOP` names (for example `GNOME`) on which the default theme
  applies. Empty or omitted means every desktop.
- `defaultTheme.defaults`
  Defaults that go with the default theme only, in the same
  `GlobalDefaults.plist`: on other desktops (or with the user's own theme
  setting) they don't apply. For example, `GSX11HandlesWindowDecorations: false`
  lets a theme that draws its own header bar do so where it is the default.
  They override `globalDefaults` with the same key.

AppImage bundled fonts (`fonts.bundle`):

Each entry is a font family the AppImage carries for hosts that lack it:

- `name`
  The family's name, used for its directory and its notice entry.
- `files`
  Font files to bundle, relative to the manifest or absolute.
- `licenseFile`
  The font's license, required. It goes to
  `<metadataRoot>/licenses/fonts/<name>.txt` and the notice report lists it.
- `license`, `homepage`
  Optional, for the notice report.

The fonts go under `<runtimeRoot>/share/fonts/<name>/`, and the backend writes
`<runtimeRoot>/etc/fonts/fonts.conf`, which `AppRun` points `FONTCONFIG_FILE`
at, with `FONTCONFIG_PATH=/etc/fonts`. That file includes the host's
`/etc/fonts/fonts.conf` first and then adds the bundled directory: the host's
configuration (its `conf.d` aliases, preferences and rendering settings) still
applies, and the bundled fonts are added to the set of fonts it chooses from. GNUstep needs this: `gnustep-back` falls back to
DejaVu Sans when a requested font is missing, and some distributions (Fedora,
for one) don't install DejaVu, so without it a GNUstep app draws no text and
shows no window. Packaging fails if the staged runtime already has an
`etc/fonts/fonts.conf`.

AppImage update settings:

- `embedUpdateInformation`
  When `true`, the backend emits standard AppImage update metadata into the
  generated `.AppImage`.
- `updateInformation`
  Optional explicit update-information string override.
- `releaseSelector`
  Selector segment used when deriving `gh-releases-zsync` metadata.
- `zsyncArtifactNamePattern`
  Pattern for the generated `.zsync` sidecar artifact name.

AppImage runtime-closure validation modes:

- `strict`
  Extract the packaged AppImage, scan bundled ELF files, reject host-escaping
  `RUNPATH` or `RPATH` entries, and fail on unresolved dependencies under the
  packaged library search path. If `validation.allowedSystemLibraries` is set,
  host-resolved libraries outside the AppDir must appear in that allowlist.
- `off`
  Skip backend ELF closure checks.

### `backends.dmg`
Important fields (see [dmg-backend.md](dmg-backend.md) for every field and its
default):
- `appBundleName`
- `volumeName`
- `artifactNamePattern` (supports `{arch}`)
- `filesystem` (`APFS`, `HFS+`)
- `format` (`UDZO`, `ULFO`)
- `applicationsLink`
- `backgroundImageRelativePath`
- `extraVolumeFiles[].source`, `extraVolumeFiles[].destination`
- `checksumSidecar`
- `updates.appcast.*` (Sparkle appcast; see [dmg-backend.md](dmg-backend.md#sparkle-appcast))
- `finderLayout` (`auto`, `applescript`, `off`)
- `finderLayoutTimeoutSeconds`
- `window.*`
- `noticeReport.enabled`
- `noticeReport.fileName`
- `signing.identity`
- `signing.resign`
- `signing.deep`
- `signing.hardenedRuntime`
- `signing.entitlementsPath`
- `signing.keychain`
- `signing.signDmg`
- `signing.additionalArguments`
- `notarization.enabled`
- `notarization.keychainProfileEnvVar`
- `notarization.staple`
- `notarization.required`
- `validation.requireSignature`
- `validation.requireGatekeeperAcceptance`
- `validation.requireBundledDependencies`
- `validation.maxArtifactBytes`
- `smoke.enabled`
- `smoke.startupSeconds`
- `smoke.arguments`
- `smoke.environment`

`notarization.keychainProfileEnvVar` names an environment variable; the
manifest never holds notary credentials.

## `provenance`
What each release was built from, in a sidecar that is safe to publish:
`<artifact-base>.provenance.json`, beside the AppImage, MSI or DMG. It has no
absolute paths from the build machine, unlike `<artifact-base>.metadata.json`.

Fields:
- `enabled`
  `true` by default.
- `libraries`
  File-name patterns (`*` and `?`, matched without regard to case) for the
  libraries to record. The default covers the GNUstep runtime:
  `libgnustep-*` (base, corebase, gui, back and its bundle), `libobjc*`,
  `libdispatch*`, `libBlocksRuntime*`
  and `dispatch.dll`. Setting it replaces the default list. Only shared
  libraries are matched (`*.so`, `*.so.*`, `*.dll`, `*.dylib`, and a file
  with no extension such as the back bundle's binary), so a pattern
  such as `libobjc*` leaves out the toolchain's `cmake/libobjc/*.cmake` files
  and static archives.

The sidecar records:
- the package id, name and version, and the backend
- the artifact's file name, size and SHA-256
- `relatedArtifacts`: the other files the same build publishes, with their file
  name, size and SHA-256. For an MSI this is the portable ZIP; for an AppImage
  it is empty.
- `source` and `packager`: the git commit of the manifest's checkout and of the
  packager, with `dirty` when tracked files had changes (null outside git)
- `gnustepVersions`: when the build ran on the reusable workflow's
  gnustep-cli-new toolchain, the gnustep-base, gnustep-gui, gnustep-make and
  libobjc2 versions it reports, the root-relative header directory, whether it
  was built from `source` or `packages`, and each source-built component's
  upstream commit. Otherwise it's null.
- `distribution`: the build machine's Linux release, such as `ubuntu 24.04`.
- `runtimeLibraries`: every bundled `.so` or DLL of an MSI or AppImage, with
  its path, SHA-256, build ID, and the package and exact source package it is
  from. `origin` is `installed` or `toolchain` (gnustep-cli-new's). The package
  fields are null for a library that is no installed package's own file. A
  toolchain library can carry patches its source package doesn't have.
- `launcherCommit`: the commit of AppImage's `type2-runtime` that an AppImage's
  launcher says it was built from, or null.
- `files`: the launch entry (`role: entry`) and each matching library
  (`role: library`), with its path relative to the AppDir, MSI install tree or
  DMG volume root, size, SHA-256 and, for an ELF file, its GNU build ID
  (`elfBuildId`). An ELF file with a dynamic section also has `elfDeclared`:
  its `soname` (null when it has none) and `needed`, the library names it asks
  for, in the file's order. An ELF file whose dynamic section can't be read has
  no `elfDeclared` key. A Mach-O file (DMG) also has `machoUuids`: one
  `{ "arch", "uuid" }` per architecture, from its `LC_UUID`, in the form
  `dwarfdump --uuid` prints. Other files have no `machoUuids` key. A PE
  file (DLL or EXE) with a CodeView debug record also has `peCodeView`: the
  PDB's `guid` and `age`, its file name (`pdb`, without the build machine's
  directory) and `symbolKey`, the GUID and age as symbol servers and Windows
  crash dumps index a PDB (`<pdb>/<symbolKey>/<pdb>`). DLLs linked without
  one (MinGW without `--build-id` or `-g`) have no `peCodeView` key. Symbolic
  links are left out; the files they point to are listed. A file whose path
  would not be relative to the payload stops packaging rather than publish a
  build machine path.

The build IDs match `readelf -n` (and the UUIDs `dwarfdump --uuid` and
macOS crash reports' binary images) and the debug-symbol servers that index by
build ID, so a crash report or a user's copy can be traced to the libs-base,
libs-gui and libs-back builds a release shipped.

`elfDeclared` matches the SONAME and NEEDED lines of `readelf -d`, except that a
name containing a path is cut to its file name. It shows which Objective-C
runtime a library was linked with: `libobjc.so.4` is usually GCC's, and
`libobjc.so.4.6` is libobjc2. It is what the file **declares**, not what the app
loads. The loader picks a file for each name at run time, from the launcher's
library paths, the RUNPATH and the user's system. To see that, run `ldd` in the
launcher's environment, or read `/proc/<pid>/maps` of the running app.

```json
{
  "provenance": {
    "libraries": ["libgnustep-*", "libobjc*", "libdispatch*", "libBlocksRuntime*", "libcmark*"]
  }
}
```

## `toolchain`
Pins the GNUstep toolchain a release must be built with: a custom toolchain
built by gnustep-cli-new (`build-custom-toolchain`) from a lock file, which
writes `gnustep-toolchain-provenance.json` into its prefix.

Fields:
- `provenanceFile`
  The toolchain's `<prefix>/gnustep-toolchain-provenance.json`. The
  `GP_TOOLCHAIN_PROVENANCE` environment variable overrides it, so CI can point
  at its cached prefix.
- `lockFile`
  Optional: the lock the toolchain must have been built from, usually
  `gnustep-toolchain.lock.json` in the app's repository. The lock's SHA-256 is
  compared both as checked out and with CRLF line endings turned into LF, so a
  Windows checkout with `core.autocrlf` still matches a toolchain built on
  Linux. To keep the bytes identical everywhere anyway, mark the lock
  `-text` in `.gitattributes`:
  `gnustep-toolchain.lock.json -text`.
- `foreignLibraries`
  Optional: file-name patterns (or payload-relative path patterns) for staged
  libraries that match `provenance.libraries` but are meant to come from
  somewhere other than the toolchain, such as a distribution's
  `libdispatch`/`libBlocksRuntime`, GCC's `libobjc`, or a `libs-back` carried
  from another build. They are reported as `FOREIGN`, with their build ID and
  the toolchain's build ID for a file of that name, instead of failing.

Relative `provenanceFile` and `lockFile` paths resolve against the directory
that holds the manifest, not the working directory. With the manifest at
`packaging/package.manifest.json` and the lock at
`scripts/gnustep-toolchain.lock.json`, write
`"lockFile": "../scripts/gnustep-toolchain.lock.json"`.

Shared validation (`validate`, and the pipeline before packaging) then fails
when:
- the provenance file is missing or isn't a gnustep-cli-new toolchain
  provenance file (`kind: custom-gnustep-toolchain-provenance`,
  `schema_version: 1`)
- `lockFile` is set and its SHA-256 differs from the lock the toolchain was
  built from: the lock (or one of its patches) changed without a rebuild
- a staged file matching `provenance.libraries` has an ELF build ID that is not
  among the toolchain's `elf_files` and isn't listed in `foreignLibraries`: the
  payload was built with a different GNUstep. The message names the file, its
  build ID and the build ID the toolchain built a file of that name with. Build IDs are compared rather than hashes, since stripping and
  `patchelf` change a file's hash but not its build ID.

The release's `<artifact-base>.provenance.json` gains a `toolchain` entry with
the toolchain's name, its lock's SHA-256 and each component's resolved commit,
without the prefix or build host. A PE (Windows) payload has no ELF build IDs to
compare; the lock check still applies.

```json
{
  "toolchain": {
    "provenanceFile": "/opt/ci-cache/gnustep/gnustep-toolchain-provenance.json",
    "lockFile": "../scripts/gnustep-toolchain.lock.json",
    "foreignLibraries": ["libdispatch*", "libBlocksRuntime*"]
  }
}
```

## `platformOverrides`
Optional per-platform overlays keyed by `windows`, `linux` or `macos`. The
entry for the target platform merges over the manifest (objects merge, arrays
and scalars replace, `null` removes a key). It cannot override
`schemaVersion` or `package`. See
[configuration-layering.md](configuration-layering.md#platform-overrides).

## Resolution
The CLI resolves manifests through layered defaults before validation and
execution:

1. core defaults
2. backend defaults
3. app manifest (with `platformOverrides.<target platform>` merged over it)

At execution time, the resolved manifest may also receive a package-version
override from:

- `-PackageVersion`
- `GP_PACKAGE_VERSION_OVERRIDE`

See [configuration-layering.md](configuration-layering.md).

See also:
- [consumer-setup.md](consumer-setup.md)
- [compliance-notices.md](compliance-notices.md)
- [update-architecture.md](update-architecture.md)
- [update-feed-contract.md](update-feed-contract.md)
