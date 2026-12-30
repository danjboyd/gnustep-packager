# AppImage Backend

## Purpose
The AppImage backend packages a staged GNUstep application into a Linux
AppImage using the shared stage-first packaging model.

## Supported Target
- clang-based GNUstep builds on Linux
- x86_64 and aarch64 AppImage artifacts, each built on a host of the same
  architecture (`backends.appimage.architecture`, defaulting to the host's)
- PowerShell 7+ orchestration on Linux hosts

## Shared Inputs
- package manifest
- staged payload
- launch contract

## Backend Responsibilities
- transform the staged payload into an AppDir
- generate `AppRun`
- render desktop metadata and icons
- generate MIME metadata from extension associations
- emit notice, metadata, and diagnostics sidecars
- emit optional updater runtime config and update-feed sidecars when updates are
  enabled
- pass native AppImage update information to `appimagetool` and surface `.zsync`
  sidecars when the active toolchain emits them
- emit AppImage artifacts and validation logs

## Host Requirements
- Linux x64 host
- `pwsh` 7+
- `gnustep-cli-new` for supported CI GNUstep toolchain bootstrap
- `ca-certificates`, `curl`, `tar`, and `gzip` for bootstrap download and
  extraction
- `squashfs-tools`
- `desktop-file-utils` for repo CI and recommended local validation
- `appimagetool` on `PATH`, or let the backend bootstrap it into
  `tools/appimage`

## Commands

```powershell
./scripts/gnustep-packager.ps1 -Command package -Manifest examples/sample-linux/package.manifest.json -Backend appimage
./scripts/gnustep-packager.ps1 -Command validate -Manifest examples/sample-linux/package.manifest.json -Backend appimage -RunSmoke
./scripts/run-packaging-pipeline.ps1 -Manifest examples/sample-linux/package.manifest.json -Backend appimage -RunSmoke
```

## Artifact Layout
The package step emits:
- `<name>-<version>-x86_64.AppImage`
- `<name>-<version>-x86_64.AppImage.zsync` when the active `appimagetool` build
  emits a zsync sidecar for update-enabled packaging
- `<artifact-base>.metadata.json`
- `<artifact-base>.provenance.json`: what the release was built from (package,
  artifact hash, source and packager commits, GNUstep libraries with their ELF
  build IDs), with no build-machine paths, so it can be published with the
  release; see `provenance` in `docs/manifest.md`
- `<artifact-base>.update-feed.json` when updates are enabled
- `<artifact-base>.diagnostics.txt`

The temporary AppDir is built under `dist/tmp/appimage/<timestamp>/`.

## Validation
Backend validation checks:
- AppImage extractability
- strict ELF runtime-closure validation by default
- required AppDir structure
- desktop entry rendering
- optional `desktop-file-validate` output when available
- smoke launch through the packaged AppImage, in a clean environment
  (`env -i`, minimal `PATH`, fresh `HOME` and XDG directories, and
  your display only with `-RunSmoke`, otherwise a private one). It fails on output that shows a missing runtime
  component or an exception, and on a GNUstep alert panel (such as the
  uncaught-exception "Critical Error" panel) still on screen after startup.
  See `docs/manifest.md`.

Supported smoke modes:

- `launch-only`
- `open-file`
- `custom-arguments`
- `marker-file`

## GNUstep Configuration
A GNUstep runtime copied from a `/usr/GNUstep` install still reads the
`GNUstep.conf` it was built with, and so looks for its backend bundle, `gdnc`,
`gpbs` and themes on the host. Set `backends.appimage.gnustepConfig.systemRoot`
to the staged GNUstep tree (for example `runtime/System`): the backend writes a
relocatable `GNUstep.conf` into the AppDir and `AppRun` points
`GNUSTEP_CONFIG_FILE` at it. `globalDefaults` and `defaultTheme` (optionally
limited to some desktops, such as `GNOME`) go into a `GlobalDefaults.plist`
beside it, below the user's own defaults. The config also gives the AppImage a
user Library of its own (`~/GNUstep/Library/AppImage/<package id>`), so themes
and bundles that a user built against the host's GNUstep aren't loaded
(`gnustepConfig.userLibrary`). See `docs/manifest.md`.

## Fonts
`gnustep-back` falls back to DejaVu Sans when a requested font isn't installed,
and not every distribution has it: Fedora installs Cantarell and Noto, and a
GNUstep app there draws no text and maps no window. List the fonts to carry in
`backends.appimage.fonts.bundle`, each with its license file. The backend copies
them into the AppDir, adds the license to the notice report, and writes a
`fonts.conf` that includes the host's configuration first and only then adds the
bundled fonts, so on hosts that have their own fonts nothing changes. See
`docs/manifest.md`.

Check the result on a host without GNUstep: the reusable workflow's
`appimage-clean-smoke-image` input launches the AppImage in such containers
(for example `ubuntu:24.04 fedora:42`), each with its distribution's default UI
fonts, under a GNOME and a non-GNOME `XDG_CURRENT_DESKTOP`. Fedora matters
here: it has no DejaVu, which `gnustep-back` falls back to.

## Programs the App Starts

`AppRun` sets `LD_LIBRARY_PATH`, `PATH`, `GNUSTEP_CONFIG_FILE` and the
manifest's `launch.env` for the app, and every process the app starts inherits
them. Before it changes any of them, `AppRun` saves the caller's values as
`GP_HOST_<name>`, lists the names in `GP_HOST_VARS` (and the ones the caller
didn't set in `GP_HOST_UNSET`), and saves the caller's directory as
`GP_HOST_PWD`.

The AppImage ships `gp-bin/xdg-open`, which `AppRun` puts first on `PATH`.
When the app opens a URL or a file it has no handler for (GNUstep's
`NSWorkspace` falls back to `xdg-open`), the wrapper restores the saved values,
unsets the AppImage runtime's `APPDIR`, `APPIMAGE`, `ARGV0` and `OWD`, changes
to the caller's directory and runs the host's `xdg-open`. The browser or viewer
it starts then loads the host's libraries, not the bundled ones.

Other programs an app starts, such as a terminal's shell, still inherit the
app's environment, unless the app starts them with `gp-host-run PROGRAM
[ARGUMENT...]`, also in `gp-bin`, or restores the `GP_HOST_*` values itself.
`docs/launch-contract.md` describes both. `docs/appimage-runpath-design.md` describes a fuller fix.

## Command-Line Arguments
`AppRun` runs the app in `launch.workingDirectory`, inside the mounted AppImage,
unless that is `{@callerDirectory}`: then the app starts in the directory it was
launched from.
Before changing into that directory, it makes relative path arguments absolute
against the directory the AppImage was started from. As a result,
`./MyApp.AppImage Pictures/x.png` opens `Pictures/x.png` relative to the
user's shell. An argument is resolved when it exists in the caller's directory,
or when it contains a `/` and is not a URL. Arguments starting with `-` (such
as `--foo=bar` or GNUstep's `-Key value`), URLs (`scheme:...`), absolute paths
and `launch.arguments` from the manifest pass through unchanged. The value
after a single-dash option is resolved only when it contains a `/`: in
`-NSDebugLog YES`, `YES` stays a value even if a file named `YES` exists, while
`-GSLogFile logs/run.txt` is resolved. File managers
and desktop launchers pass absolute paths or `file://` URLs, so those launches
are unaffected.

## Known Limitations
- an AppImage is built on a host of its own architecture: there is no cross
  build or emulation
- the staged Linux payload must still include its runtime closure; the backend validates that closure but does not harvest missing libraries for you
- the backend does not currently drive `linuxdeploy` or distro-specific helpers

## CI Usage
Use `.github/workflows/package-gnustep-app.yml` with `backend: appimage`.
By default the reusable workflow selects `["ubuntu-24.04"]` (pinned; see
"AppImage Runner Image" in `docs/github-actions.md`) and installs
`gnustep-cli-new` bootstrap prerequisites, `squashfs-tools`, and
`desktop-file-utils`. It then runs the `gnustep-cli-new` bootstrap smoke before
calling the shared pipeline wrapper.

Downstreams can override:

- `runs-on-appimage` for self-hosted runner labels or a newer hosted image
- `skip-default-host-setup` when the runner is already provisioned
- `appimage-apt-packages` to change the default apt package list
- `gnustep-cli-manifest-url`, `gnustep-cli-bootstrap-url`, and
  `gnustep-cli-root` to test or pin the selected upstream toolchain manifest;
  `gnustep-cli-bootstrap-sha256` is the digest the bootstrap script must match
- `preflight-shell` and `preflight-command` for repo-specific bootstrap work

## Related Docs
- [../../docs/appimage-requirements.md](../../docs/appimage-requirements.md)
- [../../docs/appimage-metadata-mapping.md](../../docs/appimage-metadata-mapping.md)
- [../../docs/appimage-appdir-design.md](../../docs/appimage-appdir-design.md)
- [../../docs/appimage-runtime-policy.md](../../docs/appimage-runtime-policy.md)
