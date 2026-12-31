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
- `libraries`: the packaged libraries the notice covers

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

- Each `.dll` or `.so` in the package is matched to the package that owns it. On
  Windows that comes from the package databases of the installed MSYS2 and of
  the GNUstep toolchain, which is made of MSYS2's packages. On Debian and
  Ubuntu it comes from `dpkg`.
- On Linux the file has to be the installed one. A stripped or relinked copy
  still counts, if it has a build ID.
- On Windows, a DLL that is no package's own copy, or whose package has no
  licence file, gets the texts of a package that has a DLL of the same name.
  The notice says so.
- MSYS2's giflib, gmp, gnutls, libidn2, libxslt, nettle and p11-kit packages
  have no licence files. The packager carries those texts itself, from each
  project's source release ([licenses/msys2](../licenses/README.md)), and the
  notice says so.
- That package's licence files go to `metadata/licenses/runtime/<package>/`
  (under your `payload.metadataRoot`), and `THIRD-PARTY-NOTICES.txt` lists the
  package. Debian's copyright files refer to longer texts, which go to
  `metadata/licenses/runtime/common-licenses/`.
- Libraries with no match, and those whose package has no licence file, are
  listed in a warning, which doesn't fail the build. They include your own
  libraries, and those from a toolchain that no package owns.
  Stage their licence files and list them in `compliance.runtimeNotices`,
  unless your notices already cover them. A notice takes a library out of the
  warning if its `libraries` has it, or if the notice or its file is named after
  it, such as `WinUITheme.txt` for `WinUITheme.dll`. The ending doesn't count:
  `libobjc`, `libobjc.so` and `libobjc.so.4` all cover `libobjc.so.4.6`.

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

## A Source Archive Beside A Public Release

The LGPL and GPL ask you to offer the exact source of the libraries you ship,
from the same place as the package. `scripts/collect-sources.ps1` collects it
from the `runtimeLibraries` in the packages' provenance files:

```powershell
./scripts/collect-sources.ps1 -Provenance dist/MyApp-1.2.3-x86_64.provenance.json, dist/MyApp-1.2.3-win64.provenance.json -OutputPath dist/MyApp-1.2.3-sources.tar
```

An AppImage starts with a small launcher from AppImage's `type2-runtime`
project, with libfuse (LGPL) and squashfuse built in. The script collects the
source of those three too. The launcher also contains musl, zstd, zlib and
mimalloc from Alpine Linux, whose licences don't ask for source; its
`scripts/docker/Dockerfile` names the Alpine release.

It downloads the source packages from MSYS2, Launchpad or snapshot.debian.org
and stops if any is missing, with a list. With `-AllowMissing` it writes the
archive anyway, and `SOURCES.md` inside names what isn't there. Add that
yourself. For now that includes the GNUstep libraries that a gnustep-cli-new
toolchain builds or patches, and any library you build yourself and don't own.
A Windows toolchain's GNUstep libraries are collected if they are MSYS2's own
unchanged builds, which the provenance file records as `msys2Build`.

A package that never leaves your organization doesn't need this.
