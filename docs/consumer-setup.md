# Consumer Setup

## Minimal Consumer Shape
A downstream app repo needs:

- a `package.manifest.json`
- a `build` command that produces app output
- a `stage` command that produces the normalized stage layout
- a staged payload that already includes the runtime notices and icons you want
  to ship

## Built-In Profiles
The manifest may opt into small built-in defaults layers through `profiles`.

Current profiles:
- `gnustep-gui`
- `gnustep-document-viewer`
- `gnustep-cmark`

These profiles are intentionally small. They provide common runtime PATH,
resource, category, and reusable host dependency defaults without hiding the
manifest shape.

## Packaged Defaults And Contracts
Consumers can now declare a few semantic packaging expectations directly in the
manifest instead of scattering them across backend-specific tests:

- `packagedDefaults.defaultTheme`
  Declares the default `GSTheme` the generated launcher should carry with
  `ifUnset` semantics and, on MSI and AppImage, seed into the packaged app's
  defaults domain on first launch.
- `packagedDefaults.appDomain`
  Declares first-run app-domain `NSUserDefaults` values to seed only when the
  packaged app has not already stored that key. This generic mechanism is
  currently implemented for Windows MSI and Linux AppImage.
- `validation.packageContract.requiredContent`
  Declares semantic packaged-content expectations such as notice reports,
  updater runtime config, bundled themes, metadata files, or updater helpers.
- `validation.installedResult`
  Declares the installed or extracted result checks that should still hold
  after MSI install or AppImage extraction.

Use `packagedDefaults.defaultTheme` for launcher behavior and `bundled-theme`
for theme payload presence. They are related but intentionally separate.
`bundled-theme` currently covers the common GNUstep runtime theme roots under
`runtime/System/Library/Themes`, `runtime/lib/GNUstep/Themes`, and
`runtime/share/GNUstep/Themes`.

For themes built from external GNUstep theme repositories, prefer declaring
`themeInputs` instead of adding app-local fetch, build, install, and copy
scripts. A required Windows theme can be declared as:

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

The shared pipeline provisions active theme inputs after the application stage
step and before validation or backend packaging. Required themes fail the run if
they cannot be resolved, built, installed, or staged. Optional themes warn and
continue. Local development checkouts can be used with `workspacePath` without
requiring submodules.

After migrating to `themeInputs`, remove downstream scripts whose only purpose
is to clone a theme repo, run `make install GNUSTEP_INSTALLATION_DOMAIN=USER`,
or copy `<Theme>.theme` into `dist/stage/runtime`. The application stage step
should stage the app payload and app-owned resources; the packager-owned
`provision` step stages declared theme bundles and emits the theme payload
report.

Generic `bundled-theme` validation checks the theme bundle directory, known
backend executable conventions, and theme resource metadata. Required, default,
or packager-provisioned themes must include `Resources/Info-gnustep.plist`; a
DLL-only `.theme` bundle is not release-valid. For app-specific expectations,
add a narrow `theme-resource` assertion instead of listing every normal theme
asset:

```json
{
  "kind": "theme-resource",
  "theme": "WinUITheme",
  "path": "Resources/ThemeImages/GSSwitch.png"
}
```

Shared `validate` without `-Backend` only checks the staged layout currently on
disk. Backend/platform-filtered theme inputs are provisioned and checked through
backend-aware commands such as `provision -Backend msi`, `package -Backend
msi`, or `validate -Backend msi`.

Use `packagedDefaults.appDomain` for packaged app preferences that should
persist after first launch. Do not use it for generic GNUstep global defaults.

If a downstream repo currently seeds these preferences itself, migrate by:

1. moving the first-run keys into `packagedDefaults.appDomain.values`
2. keeping any theme choice under `packagedDefaults.defaultTheme`
3. staging a real GNUstep `defaults` tool in the packaged runtime so the
   backend launcher can seed the app domain
4. removing repo-local first-run seeding code once package validation covers
   the intended behavior

## Expected Stage Layout

```text
<stage-root>/
  app/
  runtime/
  metadata/
```

Recommended metadata subdirectories:

```text
<stage-root>/metadata/
  icons/
  licenses/
```

## Windows MSI Onboarding
For the current MSI backend, the consumer should:

1. build with MSYS2 `CLANG64`
2. stage a self-contained GNUstep payload under `runtime/`
3. stage any shipped notice files under `metadata/licenses/`
4. enable `backends.msi`
5. provide a stable `upgradeCode`
6. run the shared pipeline wrapper locally before wiring CI
7. declare app-specific MSYS2 host packages under
   `hostDependencies.windows.msys2Packages` when the default GNUstep baseline
   is not enough

The reusable workflow's default MSI host setup installs a GNUstep-capable MSYS2
`CLANG64` bootstrap shell and then provisions the GNUstep toolchain through
`gnustep-cli-new`. Downstream apps remain responsible for app-specific
dependencies such as `mingw-w64-clang-x86_64-cmark`, either directly under
`hostDependencies.windows.msys2Packages` or through a reusable profile such as
`gnustep-cmark`.

## Linux AppImage Onboarding
For the AppImage backend, the consumer should:

1. build on a Linux x64 host with PowerShell 7+ (or an arm64 one, for an arm64
   AppImage)
2. stage a self-contained payload under `app/`, `runtime/`, and `metadata/`
3. stage a packaged `.png` icon and point `backends.appimage.iconRelativePath`
   at it
4. enable `backends.appimage`
5. provide a stable `desktopEntryName`
6. choose an AppImage smoke mode under `backends.appimage.smoke`
7. declare extra Linux host packages under `hostDependencies.linux.aptPackages`
   when the documented AppImage host baseline is not enough, or layer in a
   reusable dependency profile such as `gnustep-cmark`
8. install `squashfs-tools` and `desktop-file-utils` before local validation or
   let the reusable workflow install them in CI

The supported CI path uses `gnustep-cli-new` to provision and smoke-test the
GNUstep build toolchain before running MSI or AppImage build, stage, package,
and validation commands. Downstream build and stage commands can assume the
selected `gnustep-cli-new` root has been added to `PATH` when
`skip-default-host-setup` is left at its default `false` value.

Use the reusable workflow's `gnustep-cli-manifest-url` and
`gnustep-cli-bootstrap-url` inputs when validating a newly published
`gnustep-cli-new` release manifest or bootstrap change. A new bootstrap URL also
needs `gnustep-cli-bootstrap-sha256` and `gnustep-cli-bootstrap-ps1-sha256`
set to its digests, or to empty strings to skip the check. On self-hosted runners
with `skip-default-host-setup: true`, the consumer owns that bootstrap and
should fail preflight if the expected `gnustep` command is unavailable.

When migrating older downstream workflows, remove hosted-runner steps that
install GNUstep directly through MSYS2 or apt. Keep app-specific prerequisites
in the manifest, and let the reusable workflow provide the default
`gnustep-cli-new` toolchain bootstrap.

For hosted Windows runners, the migration target is the reusable MSI workflow
with default host setup enabled. The workflow installs an MSYS2 `CLANG64`
bootstrap shell, runs the `gnustep-cli-new` smoke, and only then runs build,
stage, package, and validation. A failed `gnustep-cli-new` smoke is a release
gate failure, not a reason to fall back to direct GNUstep MSYS2 package
installation.

For self-hosted Windows runners, set `runs-on-msi` to your runner labels and
use `skip-default-host-setup: true` only when the runner already provides the
expected MSYS2/GNUstep baseline. Add a `preflight-command` that proves the
selected `gnustep` command and app-specific host packages are present, and keep
those app-specific packages declared under
`hostDependencies.windows.msys2Packages`.

Recommended AppImage smoke modes:

- `launch-only` for normal GUI apps that should just start successfully
- `open-file` for document apps that should open a staged sample document
- `custom-arguments` for app-specific automation flags
- `marker-file` only when the app intentionally participates in that harness

The backend bootstraps `appimagetool` automatically when it is not already on
`PATH`.

## Updater Onboarding
Once packaging works locally, an app can opt into the updater companion path:

1. enable the manifest `updates` block
2. configure stable backend feed URLs
3. make an Ed25519 key pair, set `updates.publicEDKey` to the public half, and
   sign the feed in your release job; packaging fails without the key
4. ship `GPUpdaterCore`
5. ship `gp-update-helper`, which installs the updates, and optionally
   `GPUpdaterUI`
6. publish the signed `.update-feed.json` sidecars to stable feed URLs

Recommended updater docs:

- [update-architecture.md](update-architecture.md)
- [update-feed-contract.md](update-feed-contract.md)
- [updater-consumer-guide.md](updater-consumer-guide.md)
- [updater-release-publishing.md](updater-release-publishing.md)

## Recommended Manifest Baseline

```json
{
  "profiles": ["gnustep-gui", "gnustep-cmark"],
  "packagedDefaults": {
    "defaultTheme": "WinUITheme",
    "appDomain": {
      "values": {
        "MyGNUstepAppFirstRunComplete": true
      }
    }
  },
  "validation": {
    "packageContract": {
      "requiredContent": [
        { "kind": "notice-report" }
      ]
    },
    "installedResult": {
      "requiredContent": [
        { "kind": "notice-report" }
      ]
    }
  },
  "compliance": {
    "runtimeNotices": [
      {
        "name": "MyParser",
        "license": "MIT",
        "stageRelativePath": "metadata/licenses/myparser.txt",
        "libraries": ["libmyparser"]
      }
    ]
  }
}
```

The packager adds the licence texts of MSYS2, Ubuntu and Debian packages and of
GNUstep itself. Declare notices only for what it can't know, such as a library
you built yourself; the build warns about each one without a text. See
[compliance-notices.md](compliance-notices.md#runtime-library-licences).

## Recommended First Run

```powershell
./scripts/run-packaging-pipeline.ps1 `
  -Manifest packaging/package.manifest.json `
  -Backend msi `
  -InstallHostDependencies `
  -RunSmoke
```

MSI validation installs the package on the machine it runs on, starts the app
and uninstalls it. It refuses when the app is already installed there. On your
own computer, add `-SkipBackendValidation` to build the MSI without installing
it.

Manifest-declared host dependencies are implemented for shared local preflight,
remote-host validation, and reusable-workflow setup in the current repo state.
On self-hosted runs with `skip-default-host-setup: true`, the workflow still
expects manifest-declared dependencies for verification, but it will not apply
workflow-only additive package inputs.

```powershell
./scripts/run-packaging-pipeline.ps1 `
  -Manifest packaging/package.manifest.json `
  -Backend appimage `
  -RunSmoke
```

The AppImage smoke launch starts the app, so a GUI app needs a display. It
runs with `-RunSmoke`, and also whenever the manifest sets
`validation.smoke.enabled`, which is on by default. With `-RunSmoke` the app
opens on your display; on a machine with no `DISPLAY` or `WAYLAND_DISPLAY`, run
it under `xvfb-run`. Without `-RunSmoke` it gets a private display and never
opens on yours, so install `Xvfb` and `xauth`. If they're missing and you have a
display, the launch is skipped with a warning. When the launch fails with no
display, the error says so and names the setting that turned it on.

## GitHub Actions
Once the local run works, call the reusable workflow documented in
[github-actions.md](github-actions.md).

Hosted-runner consumers can usually rely on the workflow defaults. Self-hosted
or more advanced consumers can override `runs-on-*`, disable default host setup,
and inject repo-owned preflight commands without forking the workflow. When
default host setup is disabled, keep app-specific dependencies in the manifest
or install them in that preflight step instead of relying on workflow-only
package-list inputs.

Related docs:
- [manifest.md](manifest.md)
- [validation-contract.md](validation-contract.md)
- [compliance-notices.md](compliance-notices.md)
- [windows-msi-triage.md](windows-msi-triage.md)
- [../backends/appimage/README.md](../backends/appimage/README.md)
- [updater-consumer-guide.md](updater-consumer-guide.md)
