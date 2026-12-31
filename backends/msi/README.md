# MSI Backend

## Purpose
The MSI backend packages a staged GNUstep application into a Windows MSI.

## Initial Target
- MSYS2 `CLANG64`
- GNUstep desktop applications
- WiX-based package generation

## Shared Inputs
- package manifest
- staged payload
- launch contract

## Backend Responsibilities
- map the staged payload into an MSI install layout
- render Windows launcher behavior
- apply MSI versioning and upgrade rules
- emit MSI artifacts and related logs

## Design Constraint
This backend must consume the shared model. It must not redefine the core
package contract around MSI-only concepts.

## Current State
The backend now implements:
- staged payload to install-tree transform
- generic Windows launcher compilation and config generation
- optional launcher icon embedding from a staged `.ico`
- best-effort runtime DLL closure from configured search roots
- WiX bootstrap, harvest, compile, and link steps
- MSI plus portable ZIP artifact emission
- package metadata and diagnostics sidecar outputs
- a publishable `<artifact-base>.provenance.json` (package, artifact hash,
  source and packager commits, GNUstep libraries with their hashes); see
  `provenance` in `docs/manifest.md`
- optional updater runtime config and update-feed sidecar outputs when updates
  are enabled
- bundled third-party notice report generation from manifest compliance entries
- backend validation for install, launch, and uninstall smoke paths. It really
  installs the MSI in the account that runs it, and refuses if the app is
  already installed; see `../../docs/windows-msi-triage.md`
- ending the GNUstep daemons (`gdnc`, `gpbs`, `gdomap`) that run from the
  install folder before install, upgrade and uninstall touch its files: GNUstep
  starts them on demand and they outlive the app, and a running `.exe` can't
  be replaced or removed. Daemons running from anywhere else are left alone.
- "Open with" registration for `integrations.fileAssociations` extensions:
  each extension lists the launcher under `OpenWithProgids` and the app is
  offered in Default Apps (`Capabilities`, `RegisteredApplications`). The
  installer never writes an extension's default handler or the user's choice,
  so it doesn't take over files another app opens. MIME entries are
  AppImage-only.
- URL scheme registration for `integrations.urlSchemes`: `Software\Classes\<scheme>`
  (HKCU for `perUser`, HKLM for `perMachine`) starts the launcher with the URL
- relative path arguments resolved against the caller's directory: the
  launcher starts the app in `launch.workingDirectory`, so before that it makes
  an argument absolute when it exists in the directory the launcher was started
  from, or when it contains `\` or `/` and is not a URL. `MyApp.exe
  docs\notes.md` from a prompt then opens the caller's `docs\notes.md`.
  Arguments starting with `-` or `/`, URLs, and rooted or drive paths pass
  through unchanged. The value after a single-dash option (`-Key value`) is
  resolved only when it contains a separator. Explorer, Open with and
  shortcuts pass absolute paths, so those launches are unaffected.

Key backend assets:
- `assets/GpWindowsLauncher.c`
- `assets/Product.wxs.template`
- `lib/msi.ps1`

Related docs:
- `../../docs/compliance-notices.md`
- `../../docs/windows-msi-triage.md`
