# Installer test coverage

This map shows which backend code the Pester suite reaches, and where the
gaps are. It was made on 2026-12-19, against main 7055969 (after #190).

## How it was made

For each `function` in the backend libraries, the map checks whether any file
under `tests/` names it. A function no test names may still run, because an
end-to-end test (`tests/linux/AppImageBackend.Tests.ps1`,
`tests/windows/MsiBackend.Tests.ps1`, `tests/macos/DmgBackend.Tests.ps1`)
builds and validates a sample package through it. Most of
`theme-metadata.ps1`'s helpers, for example, run inside the tests of
`ConvertFrom-GpPlistText` and the theme reports. So "untested" here means "no
test aims at it", which matters most for pure functions with many inputs.

Counts include this branch's new tests.

| Library | Functions | Named by no test |
| --- | ---: | ---: |
| `backends/appimage/lib/appimage.ps1` | 77 | 51 |
| `backends/appimage/lib/theme-metadata.ps1` | 29 | 20 |
| `backends/msi/lib/msi.ps1` | 74 | 42 |
| `backends/dmg/lib/dmg.ps1` | 44 | 28 |

To rebuild the list:

```sh
for f in backends/*/lib/*.ps1; do
  for fn in $(grep -oP '^function \K[\w-]+' "$f"); do
    grep -rqw -- "$fn" tests || echo "$f $fn"
  done
done
```

## Gaps, most important first

1. **AppRun shell quoting** (`Convert-GpAppImageValueToShellExpression`,
   `Escape-GpShDoubleQuotedLiteral`). Every manifest string that reaches the
   AppImage's AppRun goes through these: environment values, launch arguments
   and app defaults. No test ran the result through sh. Now covered by
   `tests/shared/AppRunQuoting.Tests.ps1`. Writing that test found three bugs:
   - backslashes came out doubled;
   - an empty environment value stopped the build;
   - text like `__GP_TOKEN_0__` was replaced with a root variable.
2. **Packaged-default literals defined twice.**
   `Convert-GpPackagedDefaultToGnustepLiteral` exists in `msi.ps1` and in
   `appimage.ps1`, and only the AppImage copy knows `stringArray`. Each backend
   runs in its own process, so neither copy hides the other today. But a change
   to one copy can silently miss the other. The new test checks that the two
   agree. Moving the function to `scripts/lib/core.ps1` would remove the risk.
3. **DMG `hdiutil` "Resource busy".** A hosted macOS runner failed main's run
   50498222665 this way. The fix and its tests are on branch
   `dmg-hdiutil-busy-retry` (`tests/shared/DmgBusyRetry.Tests.ps1`).
4. **Desktop entry and MIME checks** (`Test-GpAppImageDesktopEntry`,
   `Get-GpAppImageMimeEntries`, `Write-GpAppImageMimePackage`). Only the sample
   app's single case runs. A table test of malformed entries (a missing `Exec`,
   a bad `MimeType` list) would run on Linux.
5. **Loader-path and RUNPATH checks** (`Get-GpAppImageLoaderPathIssues`,
   `Get-GpAppImageRunpathIssues`, `Get-GpAppImageReadElfDynamicInfo`). These
   parse `readelf` output. Canned output, as the DMG `otool` tests use, would
   cover `$ORIGIN`, absolute and missing paths without building a binary.
6. **MSI signing settings** (`Get-GpMsiSigningSettings`, 3 callers). They are
   only reached on Windows with signing turned off. The settings resolution is
   pure and could run in a shared test.
7. **Artifact metadata writers** (`Write-Gp*ArtifactMetadata`, 100–185 lines
   each). The end-to-end tests read a few fields. A schema check of the whole
   file would catch a dropped field.
