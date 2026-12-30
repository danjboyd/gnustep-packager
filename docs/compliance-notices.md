# Compliance and Notices

## Purpose
Phase 9A adds a simple rule: packaged runtime contents should be traceable
without opening backend internals or reverse-engineering the staged payload.

The manifest supports this through `compliance.runtimeNotices`.

## Manifest Shape
Each `runtimeNotices` entry may declare:

- `name`
- `version`
- `license`
- `source`
- `homepage`
- `stageRelativePath`

`stageRelativePath` should point to a staged notice or license file that will be
bundled into the package payload, typically under `metadata/licenses/`.

## MSI Outputs
The MSI backend now emits:

- an installed notice report at `<install-root>/<metadataRoot>/THIRD-PARTY-NOTICES.txt`
- an artifact sidecar at `<artifact-base>.metadata.json` listing declared notice
  entries and bundled file paths

## Runtime Library Licences
The MSI and AppImage backends add the licence texts of the third-party
libraries your stage step copied from the build machine. No manifest entry is
needed.

- Each `.dll` or `.so` in the package is matched to the installed package that
  owns it: with `pacman` on Windows (MSYS2), and with `dpkg` on Debian and
  Ubuntu.
- On Linux the file has to be the installed one. A stripped or relinked copy
  still counts, if it has a build ID.
- On Windows most libraries come from the GNUstep toolchain, which has MSYS2's
  packages in versions of its own. The toolchain's licence files are used for
  its copies. For any other build of a library, the texts are those of the
  installed package that has a DLL of the same name, and the notice says so.
- That package's licence files go to `metadata/licenses/runtime/<package>/`
  (under your `payload.metadataRoot`), and `THIRD-PARTY-NOTICES.txt` lists the
  package. Debian's copyright files refer to longer texts, which go to
  `metadata/licenses/runtime/common-licenses/`.
- Libraries with no match, and those whose package has no licence file, are
  listed in a warning, which doesn't fail the build. They include your own
  libraries, those from a toolchain that no package owns, and all of them on a
  build machine without `pacman` or `dpkg`.
  Stage their licence files and list them in `compliance.runtimeNotices`,
  unless your notices already cover them. A library named like a notice or its
  file, such as `WinUITheme.dll` and `WinUITheme.txt`, isn't in the warning.

This covers the licence texts only. Some licences ask for more, such as access
to the source, and that stays with you. The DMG backend doesn't do this.

## Example

```json
{
  "compliance": {
    "runtimeNotices": [
      {
        "name": "GNUstep Base",
        "version": "1.31.0",
        "license": "LGPL-2.1-or-later",
        "source": "MSYS2 clang64 runtime payload",
        "homepage": "https://gnustep.org/",
        "stageRelativePath": "metadata/licenses/gnustep-base.txt"
      }
    ]
  }
}
```

## Consumer Guidance
- Stage real license or notice files alongside the payload, not only URLs.
- Keep notice entries aligned with the actual bundled runtime contents.
- Prefer stable relative paths under `metadata/licenses/` so downstream review
  stays predictable across backends.
