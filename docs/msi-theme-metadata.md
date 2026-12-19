# MSI Theme Metadata (design)

Status: agreed with gnustep-themes on 2026-11-30. Phase 1 is implemented
(`Write-GpMsiThemeReport`, `New-GpThemeReport`,
`Get-GpDefaultsStoreDescriptor`); phase 2 is held. The format is in
**Decisions** below, which overrides anything earlier in this note. It covers
theme-bundling gap 4 (`docs/theme-bundling.md`).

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

**Held** (Decision 2). When it's built, it uses `schema: 2` with a generic
`artifact: { kind: "msi", fileName, sizeBytes, sha256, ... }` binding
(Decision 1), never an `msi` key under schema 1. It's written after WiX (and after signing, when signing is on),
so the sha256 is the shipped file's. A stale sidecar is removed when the build
has no themes, as for the AppImage. A binding check,
`Test-GpMsiThemeSidecarBinding`, mirrors the AppImage one.

## Decisions (gnustep-themes, 2026-11-30)

gnustep-themes owns the reader (Theme Settings, `GTSAppImageSidecar.m`) and
answered the four questions:

1. **Sidecar shape: `schema: 2` with a generic `artifact`.** It looks like
   `{ kind, fileName, sizeBytes, sha256, ...kind-specific }`. The keys keep
   their schema-1 names: `themes[]`, `defaults{seeds, seedDomain,
   globalDefaultsTheme, env}`, `app{runtimeDomainHint,
   runtimeDomainHintSource}` and `package{id}`. Only the binding moves.
   - The AppImage sidecar **stays at schema 1**, because every shipped Theme
     Settings rejects any other schema. It moves to schema 2 only after a
     Theme Settings release that reads it.
   - Today's reader refuses an MSI sidecar cleanly ("unsupported sidecar
     schema 2").
2. **Phase 1 only for now.** The Windows editor is read-only, and there's no
   consumer for an MSI that hasn't been installed. Phase 2 is held. When
   gnustep-themes adds an "installed MSI" view, it will read
   `<INSTALLDIR>/metadata/gnustep-packager-theme-report.json`, and it will
   say before it depends on fields there.
3. **Name the defaults store, as the packaged runtime really uses it.** Don't
   assume the registry. gnustep-themes measured MSYS2 CLANG64 GNUstep:
   `defaults write` wrote `%USERPROFILE%\GNUstep\Defaults\<domain>.plist`
   and nothing under `HKCU\Software\GNUstep`, because that GNUstep.conf has
   `GNUSTEP_USER_DEFAULTS_DIR=GNUstep/Defaults`. `:REGISTRY:` there would
   mean the registry. The report gets:

   ```jsonc
   "defaults": {
     "store": {
       "kind": "files",            // "files", "registry", or "unknown"
       "source": "GNUstep.conf",   // or "build-default"
       "userDefaultsDir": "GNUstep/Defaults",  // files only: verbatim from GNUstep.conf
       "relative": true            // files only: false when userDefaultsDir is absolute; a relative value is under the user's home
     }
   }
   ```

   The editor refuses to edit a registry store, so this field lets it say
   "can't edit" for the right reason.

   **No `verified` in the report** (gnustep-themes, 2026-12-03). The report
   is written into the payload before WiX or appimagetool runs, so it can
   say only what the build configured. A field that's always `false` tells a
   reader nothing, and it would contradict a check that passed. Whether a
   seed really lands in the store is a fact about one built artifact, so
   validation records it in `<artifact-base>.metadata.json` beside the
   artifact, never inside it:

   ```jsonc
   "themeDefaultsStore": {
     "kind": "files",
     "configuredPath": "GNUstep/Defaults",   // the report's userDefaultsDir
     "foundPath": "<private home>/GNUstep/Defaults/<domain>.plist",
     "verified": true,
     "checkedBy": "msi validation (hosted runner)",
     "sha256": "<the artifact's sha256>"
   }
   ```

   The check runs only on a hosted runner, or under a private home it has
   proved is private. On Linux, that means `GNUSTEP_CONFIG_FILE` pointing at
   a scratch conf with mode 644; gnustep-base ignores a group-writable conf.
   It must also resolve the effective defaults directory first, and refuse
   to run unless that is inside the temp root. A `registry` store is checked
   only on a hosted runner, because nothing redirects HKCU (Dan's #8624).
   **Built for the MSI** (`Test-GpMsiDefaultsStoreSeed`, after the smoke
   launch in validation):
   - It runs only when `GITHUB_ACTIONS` is `true`. Off a hosted runner it
     logs that it was skipped and writes nothing.
   - It reads the installed report's `defaults.store`, `seedDomain` and
     GSTheme seed. It then looks for the seed where gnustep-base puts it: the
     home is `HOMEDRIVE`+`HOMEPATH`, else `USERPROFILE`, and the registry
     store is `HKCU\Software\GNUstep\Defaults\<domain>`. It only reads.
   - It writes the record into the MSI's `metadata.json`.
   - `verified` is `true` only for a `files` or `registry` store where the
     seed was found. An `unknown` store is never verified, even when the seed
     turns up in the usual place (`~/GNUstep/Defaults`, then the registry).
   - A seed missing from a named store is a warning (`::warning::` on CI),
     not a failure, with `verified: false`. Making it a gate is a separate
     decision.

   The AppImage check isn't built yet.
4. **Paths:** forward slashes, relative to `INSTALLDIR`: no drive letter,
   leading slash, `..` or backslash. The binding's `fileName` stays a plain
   file name.

### Phase 1, as it will be built

- **The generator:** `New-GpThemeReport -PayloadPrefix` (`usr/` for the
  AppImage, `""` for the MSI). It writes a formatVersion 2 report into the
  MSI's harvested stage copy before WiX runs.
- **`defaults.store`:** read from the payload's GNUstep.conf. When the conf
  sets `GNUSTEP_USER_DEFAULTS_DIR`, `kind` is `registry` for `:REGISTRY:`, and
  `files` otherwise, with `userDefaultsDir` verbatim and `relative` saying
  whether it's absolute. When the conf doesn't set it, the store is whatever
  gnustep-base was built with, which the payload can't show: `kind: "unknown"`,
  `source: "build-default"`. A wrong `files` would send the editor to a store
  that isn't there. Whether the seed lands there is recorded beside the
  artifact by validation, not in the report (Decision 3).
- **The AppImage report** gets the same `defaults.store` field, with the same
  name and shape, worked out from its GNUstep.conf the same way. Its sidecar
  can carry it too, still at schema 1: shipped readers ignore unknown keys.
- **No sidecar beside the MSI** until gnustep-themes asks for one.
- **The MSI's GNUstep.conf:** gnustep-base on Windows finds GNUstep.conf
  relative to its own DLL. The report reads
  `runtime/etc/GNUstep/GNUstep.conf` (the MSYS2 layout), else the payload's
  only `etc/GNUstep/GNUstep.conf`. With none, or more than one, the store is
  `unknown`.
- **`search`** in the MSI report has `gnustepConfig: false`, because the
  packager writes no GNUstep.conf for the MSI, and
  `order: ["user", "host-configured"]`: the runtime's own conf decides.

## Not Proposed

- No registry probing or install discovery: finding the installed app is the
  configurator's job, for example from the Uninstall key or the Start menu
  shortcut.
- No upload: as with the AppImage, whether a release publishes the sidecar is
  the app's own release step.
