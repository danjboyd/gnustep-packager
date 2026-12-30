# Design

Read this before you plan a change to `gnustep-packager`. It says what the
packager is for, the rules it won't break, and what belongs somewhere else.
The details are in [docs/architecture.md](docs/architecture.md) and the other
documents linked here. If this page and one of them disagree, that's a bug:
please report it.

## What it's for

`gnustep-packager` turns one staged GNUstep app into an installer people can
use: a Windows MSI, a Linux AppImage or a macOS DMG. An app describes itself
once, in `package.manifest.json`. The packager builds, stages, packages and
checks it the same way on a developer's machine and in CI. It also provides an
updater library that apps can use to update themselves.

## Rules it won't break

1. **Everything comes from the staged payload.** Backends package what's under
   the stage root. They don't search build output for missing files, and they
   don't change the staged files.
   See [docs/staging-contract.md](docs/staging-contract.md).
2. **The shared model doesn't know about formats.** Registry keys, WiX IDs and
   AppDir paths stay in `backends/<name>/`. Settings shared by every backend
   must make sense for all of them.
3. **No app or theme is special.** Shared code never names, detects or favors
   one. If your app needs something, add a manifest setting that any app could
   use.
4. **The manifest is explicit.** Settings are declared, documented and in the
   schema. The packager doesn't guess, and says so when it ignores a setting.
5. **Launch settings are written once.** The launch contract is turned into a
   Windows launcher or a Linux `AppRun`. Defaults such as the theme give way to
   what the user has already set.
   See [docs/launch-contract.md](docs/launch-contract.md).
6. **Existing manifests keep working.** A new setting is optional, and leaving
   it out keeps today's behavior. A change that alters existing packages is
   agreed with the owner first. Its changelog entry says what changes, who is
   affected and how to keep the old behavior or move to the new one. The apps
   affected hear about it before the release.
7. **A failure looks like a failure.** A failed step ends with a nonzero exit
   code and a message that says what to do. A check that was skipped is never
   reported as passed.
8. **Local and CI runs match.** The workflow calls the same scripts you can run
   yourself. Packaging logic doesn't live only in a workflow file.
9. **The app finds updates; the helper installs them.** The app process never
   replaces its own files. The update feed is a documented contract:
   supported apps on the same version of it must be able to read new feeds. An
   incompatible change needs a new contract version and a way for installed
   apps to move to it. See
   [docs/update-architecture.md](docs/update-architecture.md) and
   [docs/update-feed-contract.md](docs/update-feed-contract.md).
10. **Apps keep their own keys.** Signing keys and passwords never go in a
    manifest, a log or this repo.

## What belongs somewhere else

| If the problem is | Change it in |
| --- | --- |
| How a control or window looks | The theme |
| Layout or control behavior | The UI library the app uses |
| A missing or broken GNUstep toolchain | `gnustep-cli-new`, or the toolchain itself |
| What one app builds, stages or bundles | That app's manifest and its build and stage scripts |
| A bug in GNUstep, WiX or `appimagetool` | That project. A workaround here needs a comment that says when it can go |

## Where a change goes

| Change | Place |
| --- | --- |
| A manifest setting | `schemas/`, the defaults in `scripts/lib/core.ps1`, and [docs/manifest.md](docs/manifest.md) |
| Behavior of one format | `backends/<name>/` and its README |
| Behavior shared by every format | `scripts/lib/`. See [docs/core-library-layout.md](docs/core-library-layout.md) |
| Updating installed apps | `updater/`, and [docs/update-feed-contract.md](docs/update-feed-contract.md) if the feed changes |

## Proposing a change

Before you write code, send the owner a few lines:

- the problem, and which layer you'd fix it in
- any new settings, with their defaults
- what apps that don't use the change would notice
- which of Windows, Linux and macOS it affects, and what happens on the others

A plain bug fix can go straight to a pull request if the packager doesn't do
what it already promises and the fix adds nothing new.

Keep each pull request to one change, with a test that fails without it.
Update the documentation and `CHANGELOG.md` in the same pull request. Leave out
private code, names, addresses and logs. Don't describe a security problem in a
public issue or pull request; contact the owner privately first.

## Tests

Run the tests for what you changed first, for example:

```powershell
./scripts/test-repo.ps1 -Path tests/shared/ManifestCheck.Tests.ps1
```

| You changed | Run first |
| --- | --- |
| The schema or manifest handling | `ManifestCheck`, `ExampleManifests`, `PlatformOverrides`, `ValidationContract` |
| The pipeline or its scripts | `PipelineFailure`, `PipelineEnvironment`, `FailureSummary` |
| The MSI backend | The `Msi*` files in `tests/shared`, then `tests/windows` on Windows |
| The AppImage backend | The `AppImage*` files in `tests/shared`, then `tests/linux` on Linux |
| The DMG backend | The `Dmg*` files in `tests/shared`, then `tests/macos` on macOS |
| The updater or its feeds | The `Updat*` files, `StaticUpdates` and `DmgAppcast` |
| Themes | The `Theme*` files, `AppImageThemeMetadata` and `MsiThemeMetadata` |
| Workflows or host setup | `ExampleWorkflows`, `HostDependencyContract`, `LogUploads`, and `tests/linux/WorkflowSurface.Tests.ps1` |

Unless the table says otherwise, the files are in `tests/shared` and end in
`.Tests.ps1`. Then run `./scripts/test-repo.ps1` for everything on your
platform. A pull request also runs the full suite and the sample packages on
Windows, Linux and macOS. Before a merge or a release, all of it must pass, and
so must the checks of the apps the change affects.

### Tests that install or launch apps

- **MSI validation installs the app on the build machine, then uninstalls it.**
  Run it only on a disposable machine. It refuses if Windows says the app is
  already installed, but that's a check, not a lock. To build an MSI elsewhere,
  pass `-SkipBackendValidation` to
  `scripts/run-packaging-pipeline.ps1`. That skips the install check, so the
  MSI still needs validating on a disposable machine.
- **Launch GUI apps by hand only through `scripts/run-gui-isolated.sh`** on
  Linux. It keeps them away from your screen and settings. It doesn't isolate
  an MSI install.
