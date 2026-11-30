# MSI Theme Metadata (design proposal)

Status: proposal, 2026-11-30. Not implemented. It closes theme-bundling gap 4
(`docs/theme-bundling.md`). It needs the theme-settings framework's owner
(gnustep-themes) to agree on the format, as the AppImage one was agreed.

## The Gap

The AppImage backend writes two theme documents
(`docs/appimage-theme-metadata.md`):

- a formatVersion 2 `gnustep-packager-theme-report.json` inside the payload;
- a `<artifact-base>.themes.json` sidecar beside the AppImage, bound to it by
  sha256.

The MSI gets neither. Its payload carries only the formatVersion 1 report that
`themeInputs` provisioning writes. That report lists provisioned themes only,
not themes the stage put there itself, and it has no `app`, `defaults` or
`search` fields. Beside the MSI there is nothing.

## Why the MSI Case Is Different

An AppImage hides its files in a squashfs that mounts at a new path each run,
so a configurator can only learn about its themes from a file outside it. An
installed MSI is a plain folder under `INSTALLDIR`. A configurator that finds
the installed app can read a report inside the payload directly.

There are two readers, then:

1. **A configurator on an installed app** reads
   `<INSTALLDIR>\metadata\gnustep-packager-theme-report.json`. It needs the
   formatVersion 2 fields, which the MSI doesn't write today.
2. **Tooling that has the `.msi` but hasn't installed it**, such as a release
   page, a catalogue or a pre-install check, needs a sidecar, as for the
   AppImage. Without one, it would have to run `msiexec /a` to read the
   payload.

## Proposal

### Phase 1: formatVersion 2 report in the MSI payload

- Generalise `New-GpAppImageThemeReport` into a backend-neutral
  `New-GpThemeReport` with a `-PayloadPrefix` parameter. The AppImage passes
  `usr/`. The MSI passes `""`, since its payload paths are relative to
  `INSTALLDIR`.
- Find themes under the MSI payload's `runtime/lib/GNUstep/Themes` and
  anything else `Find-GpPayloadThemeBundles` finds, with the same
  `origin: themeInputs | stage` rule.
- **`defaults`:**
  - `seeds` come from `Get-GpMsiAppDomainDefaults`. The launcher writes
    `GSTheme` with `defaults.exe` on each launch when the key is absent, so it
    gets the same `each-launch-if-absent` policy and rank 1.
  - `env` comes from the launch contract, as for the AppImage.
  - There is no `globalDefaultsTheme`: the MSI writes no GNUstep.conf
    default-theme entry.
- **`search`:** describes the MSI's GNUstep.conf, so a configurator knows
  whether the user's `~/GNUstep/Library` is searched before the payload's.
- **Where it's written:** into the stage copy that WiX harvests, before WiX
  runs. The stage's own v1 report, which the theme-reuse check reads, stays
  as it is, the same split as for the AppImage.

### Phase 2: `<artifact-base>.themes.json` beside the MSI

The same document as the AppImage sidecar, with the artifact block for an
MSI. Two shapes to choose between (question 1 below):

- **(a)** Keep `schema: 1` and add an `msi` object in place of `appimage`:
  `{ fileName, sizeBytes, sha256, architecture, productVersion, upgradeCode }`.
  A reader picks whichever key is present.
- **(b)** `schema: 2` with a generic `artifact: { kind: "msi" | "appimage",
  fileName, sizeBytes, sha256, architecture, ... }`. The AppImage would then
  move to schema 2 too, or write both shapes for a while.

Either way, it's written after WiX (and after signing, when signing is on),
so the sha256 is the shipped file's. A stale sidecar is removed when the build
has no themes, as for the AppImage. A binding check,
`Test-GpMsiThemeSidecarBinding`, mirrors the AppImage one.

## Questions for gnustep-themes

1. **Shape:** (a) `schema: 1` plus an `msi` key, or (b) `schema: 2` with a
   generic `artifact`?
2. **Phase 2 need:** does the configurator need the sidecar on Windows, or is
   the installed report (phase 1) enough? If phase 1 is enough, phase 2 can
   wait.
3. **Defaults store:** on Windows, gnustep-base keeps user defaults in the
   registry (`HKCU\Software\GNUstep\...`) unless the defaults format is
   changed. The report can say which store the launcher's `defaults.exe`
   writes to. Does the configurator want that named in `defaults`
   (`store: "registry"`)?
4. **Installed paths:** paths relative to `INSTALLDIR`, with backslashes or
   forward slashes? The AppImage report uses forward slashes.

## Not Proposed

- No registry probing or install discovery: finding the installed app is the
  configurator's job, for example from the Uninstall key or the Start menu
  shortcut.
- No upload: as with the AppImage, whether a release publishes the sidecar is
  the app's own release step.
