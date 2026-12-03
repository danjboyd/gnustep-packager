# GNUstep CLI New Integration

`gnustep-cli-new` is the default GNUstep toolchain bootstrap path for supported
Windows/MSI and Linux/AppImage CI packaging flows.

The packager remains responsible for manifest resolution, staging validation,
backend transforms, AppImage generation, package validation, release sidecars,
and diagnostics. `gnustep-cli-new` is responsible for provisioning and checking
the GNUstep build toolchain that downstream build and stage commands use before
the staged payload is packaged.

## Default Baseline

The supported default release manifest is:

```text
https://github.com/danjboyd/gnustep-cli-new/releases/download/v0.1.8/release-manifest.json
```

The supported default bootstrap script is:

```text
https://github.com/danjboyd/gnustep-cli-new/releases/download/v0.1.8/gnustep-bootstrap.sh
```

The reusable workflow records both values in the `gnustep-cli-new` logs so a
failed run identifies which upstream artifact set was tested.

## Local Smoke Test

Use the repo-owned smoke script to validate a clean Linux host or container:

```sh
GP_GNUSTEP_CLI_ROOT=/tmp/gnustep-cli-new \
GP_GNUSTEP_CLI_LOG_ROOT=dist/logs/gnustep-cli-new \
./scripts/ci/gnustep-cli-new-bootstrap-smoke.sh
```

The smoke path downloads the bootstrap script, runs:

```sh
gnustep-bootstrap.sh --json --yes setup
```

Then it checks:

- `gnustep --version`
- `gnustep doctor --json`
- `gnustep new cli-tool HelloPackager --json`
- `gnustep build --json`
- `gnustep run --json`

The hosted Windows MSI path currently runs the built `HelloPackager.exe`
directly after `gnustep build --json`. This keeps the hosted packager gate
blocked on managed toolchain build/run viability without depending on older
published `gnustep-cli-new` artifacts that still resolve tool runs to the
POSIX-style `./obj/<target>` path.

The script writes selection, setup, doctor, build, run, and blocker-report logs
under `GP_GNUSTEP_CLI_LOG_ROOT`.

## Workflow Inputs

`.github/workflows/package-gnustep-app.yml` exposes:

- `gnustep-cli-manifest-url`
- `gnustep-cli-bootstrap-url`
- `gnustep-cli-bootstrap-sha256` and `gnustep-cli-bootstrap-ps1-sha256`
- `gnustep-cli-root`
- `toolchain-variant`: `stock` (the default) or `patched`

Use these inputs to test a newly published upstream manifest or bootstrap
change without editing packager backend code. The downloaded bootstrap script
must match its digest input before it runs; an overridden bootstrap URL needs
its own digest, or an empty one to skip the check.

### The patched Windows toolchain (`toolchain-variant`)

gnustep-cli-new v0.1.9 and later publish a *patch layer* for the Windows
toolchain: rebuilt copies of four files (the gnustep-base and gnustep-gui DLLs,
`gpbs.exe` and the back bundle's DLL) carrying GNUstep fixes that aren't in the
MSYS2 release yet. v0.1.9's layer has 18 patches: win32 DPI, window sizing and
pasteboard images, Cairo hinting, theme switching, and a base hashing fix.
`gnustep setup --variant patched` lays it, and the install records the variant
in `state/cli-state.json`.

`toolchain-variant: patched` asks the MSI path for that toolchain:

```yaml
jobs:
  msi:
    uses: danjboyd/gnustep-packager/.github/workflows/package-gnustep-app.yml@v0.1.14
    with:
      manifest-path: package.manifest.json
      backend: msi
      toolchain-variant: patched
      gnustep-cli-manifest-url: https://github.com/danjboyd/gnustep-cli-new/releases/download/v0.1.9/release-manifest.json
      gnustep-cli-bootstrap-url: https://github.com/danjboyd/gnustep-cli-new/releases/download/v0.1.9/gnustep-bootstrap.sh
      gnustep-cli-bootstrap-sha256: 3fca82d1b20f58af3bd97ef84c7991e8d0061be80eddc613d3b3b47c6e6a6895
      gnustep-cli-bootstrap-ps1-sha256: 4d39c0e45c618dd38dad533bdc6decd9a4b4cbd92b913084b1d75043298e7bf7
```

(Use the packager release that first carries `toolchain-variant` in place of
`@v0.1.14`.)

- **MSI and AppImage.** gnustep-cli-new has no layer for macOS, so `patched`
  with `dmg` fails before setup. The Linux layer is described below.
- **Needs v0.1.9 or later (v0.1.10 for AppImage).** The packager's default
  pin is still v0.1.8, which has no layer, so pin the manifest and bootstrap
  as above. A release-asset manifest older than the backend's first layer
  fails before setup.
- **Checked after setup.** If the toolchain doesn't report `patched`, the run
  fails rather than package a stock toolchain under a patched name. The log
  lists the layer's release and each patch id. The "Report GNUstep Toolchain
  Versions" line ends with "patched variant: N carried patch(es)", and the
  provenance sidecar's `gnustepVersions` gains `variant` and `patches`.
- **Carried files are protected.** A package in `msys2-package-urls` that
  would replace one of the layer's files is refused with the clashing paths.
  Laying MSYS2's own build over a patched DLL would quietly undo the patches.

### The patched Linux toolchain (AppImage)

gnustep-cli-new v0.1.10 and later also publish a layer for each Linux target.
It replaces four files under the toolchain root: the back bundle
(`Local/Library/Bundles/libgnustep-back-032.bundle/libgnustep-back-032`) and
`Local/Library/Libraries/libgnustep-gui.so`, `.so.0.32` and `.so.0.32.0`. The
three gui names are **three real copies**, not a file and two links. v0.1.14's
layer carries 20 patches, among them the Command-key key bindings, live theme
switching, and the X11 window-type, shadow and rounded-corner series.

```yaml
jobs:
  appimage:
    uses: danjboyd/gnustep-packager/.github/workflows/package-gnustep-app.yml@<release>
    with:
      manifest-path: package.manifest.json
      backend: appimage
      toolchain-variant: patched
      gnustep-cli-manifest-url: https://github.com/danjboyd/gnustep-cli-new/releases/download/v0.1.14/release-manifest.json
      gnustep-cli-bootstrap-url: https://github.com/danjboyd/gnustep-cli-new/releases/download/v0.1.14/gnustep-bootstrap.sh
      gnustep-cli-bootstrap-sha256: b6731481db237651045c844af409fd06711bbd96ecfc9ce569f09cffead22b94
      gnustep-cli-bootstrap-ps1-sha256: 7a36112085576072007e6d0f2c5b8a96926b00d8683826d5cc76ed24fd0aff75
```

- **Setup and check.** The bootstrap gets `--variant patched`, and a "Check
  Toolchain Variant (Linux)" step fails the run unless the root reports
  `patched`. It logs the layer's release, patch ids and carried files.
- **Stage all three gui copies.** Your stage script copies the GNUstep
  runtime into the AppImage, so it must take the patched files from the
  toolchain root (`$GP_GNUSTEP_CLI_ROOT`). Copy each of the three
  `libgnustep-gui.so*` names, plus the back bundle if you ship it. Don't copy
  one name and recreate the others as links to an older copy.
- **Stock copies fail validation.** The layer records each file's stock and
  patched digest. When the build's toolchain is patched, AppImage validation
  hashes every AppDir file with a carried file's name. It fails if one is the
  stock build, naming the file, because the app would lose the fixes without
  any other sign. Files with other names, and copies built elsewhere, aren't
  judged.
- **libXfixes.** The patched back bundle links `libXfixes.so.3`. If you bundle
  X libraries, bundle it too: the strict runtime-closure check reports it as
  missing otherwise. gnustep-cli-new v0.1.10 also lists `unzip` and libXfixes
  as host prerequisites for setup.

### Pinning only the manifest

The bootstrap URL and its digests follow the packager release, but
`gnustep-cli-manifest-url` stays whatever the caller sets. A caller that pins
only the manifest therefore runs the default bootstrap script against an older
manifest. The script verifies the manifest's signature against the trust keys
built into it before it uses anything in the manifest.

| Default bootstrap | Pinned manifest | Result (Linux, 2026-11-17) |
| --- | --- | --- |
| v0.1.8 | v0.1.7 | installs 0.1.7 |
| v0.1.7 | v0.1.8 | installs 0.1.8 |
| v0.1.7 or v0.1.8 | v0.1.0-dev | refused: "the release manifest signature did not verify against the pinned trusted key" |

The `v0.1.0-dev` manifest's signature doesn't verify against the keys built into
the v0.1.7 and v0.1.8 bootstraps. A caller still pinning it can't bootstrap
on the default path, whatever packager release it uses. Drop the
`gnustep-cli-manifest-url` input so that it follows the packager's default, or
pin a stable release. To keep an old manifest, pin `gnustep-cli-bootstrap-url`
and both digests to the same release.

The reusable workflow checks this before the bootstrap runs. When the manifest
and bootstrap URLs are GitHub release assets from different tags, the "Check
gnustep-cli-new Pins" step raises a warning annotation, for example "gnustep-cli-manifest-url is from
v0.1.0-dev but the bootstrap is from v0.1.8… setup will be refused". It
doesn't fail the job. A stable pair can work, as in the table above, and a
custom URL that isn't a release asset isn't checked.

A matched pin for v0.1.7, with the digests of that release's scripts (computed 2026-11-17):

```yaml
gnustep-cli-manifest-url: https://github.com/danjboyd/gnustep-cli-new/releases/download/v0.1.7/release-manifest.json
gnustep-cli-bootstrap-url: https://github.com/danjboyd/gnustep-cli-new/releases/download/v0.1.7/gnustep-bootstrap.sh
gnustep-cli-bootstrap-sha256: 1580d5ddcf774716bc2caa614cb4c217c19ead1645f4362f58ad12277345c961
gnustep-cli-bootstrap-ps1-sha256: 867308a2c1c3febd9a7800564eb131a899db67c2ccc9c5d03d4b921c4b387420
```

When `skip-default-host-setup: false`, the workflow runs the bootstrap smoke
before packaging for both supported backends.

For `backend: appimage`, the workflow:

1. installs the Linux host baseline, including `ca-certificates`, `curl`,
   `tar`, `gzip`, `squashfs-tools`, and `desktop-file-utils`
2. runs the `gnustep-cli-new` bootstrap smoke
3. adds the selected `gnustep-cli-new` root to `PATH`
4. runs the normal shared packaging pipeline

For `backend: msi`, the workflow:

1. starts an MSYS2 `CLANG64` shell as the Windows bootstrap host
2. installs only bootstrap shell prerequisites plus manifest-declared MSYS2
   host packages
3. runs the `gnustep-cli-new` bootstrap smoke from that shell
4. adds the selected `gnustep-cli-new` root to `PATH`
5. runs the normal shared packaging pipeline

When `skip-default-host-setup: true`, the caller owns provisioning. The
workflow still runs the shared package pipeline, but it does not install or
smoke-test `gnustep-cli-new`.

## Blocker Policy

Failures in the supported `gnustep-cli-new` bootstrap path are blockers for MSI
and AppImage CI unless they are clearly caused by downstream app commands or
packager staging/package logic.

Record upstream bootstrap or artifact failures in
[gnustep-cli-new-upstream-requests.md](gnustep-cli-new-upstream-requests.md)
with:

- host OS and runner/container details
- selected manifest URL
- selected bootstrap URL
- resolved artifact IDs when available
- `gnustep --version` and `gnustep doctor --json` output when they run
- failing command output

Do not silently fall back to legacy repo-local GNUstep setup on the supported
default path.

The smoke script writes `gnustep-cli-new-blocker-report.md` into the log root
on both success and failure. On failure, that file is the ready-to-copy upstream
report body. The reusable workflow uploads the `gnustep-cli-new` log directory
as a dedicated diagnostic artifact even when later packaging steps fail.

See [windows-gnustep-cli-new-hardening.md](windows-gnustep-cli-new-hardening.md)
for the Windows/MSYS2 hosted-runner evidence contract and failure
classification guidance.

## Migration Notes

Downstream projects should remove workflow-local GNUstep installation steps
from default hosted-runner packaging jobs. The reusable workflow owns the
standard bootstrap path when `skip-default-host-setup` is `false`.

Keep app-specific build prerequisites in the package manifest:

- `hostDependencies.windows.msys2Packages`
- `hostDependencies.linux.aptPackages`
- reusable profiles such as `gnustep-cmark`

Use workflow package inputs only as temporary overrides while default host setup
is enabled. For self-hosted runners with `skip-default-host-setup: true`, make
the caller preflight run `gnustep --version` and `gnustep doctor --json` against
the expected toolchain before packaging.

## Strict TLS (gnustep-cli v0.1.5 and later)

From v0.1.5, gnustep-cli builds gnustep-base with strict host verification on
by default. An app that fetches https through GNUstep (`NSURLSession`,
`NSURLConnection`, `NSStream` with TLS, or the updater) refuses the connection
when it can't read any trusted certificate authorities. gnustep-base looks for
them in this order, and uses the first one that is set:

1. the `GSTLSCAFile` user default
2. the `GS_TLS_CA_FILE` environment variable
3. the `SSL_CERT_FILE` environment variable
4. the system trust store, through the bundled libgnutls
5. only if that fails, `GSTLS/ca-certificates.crt` in gnustep-base's resources

In a package, step 4 is the trust-store path compiled into the libgnutls you
bundle. A library built on Debian or Ubuntu reads
`/etc/ssl/certs/ca-certificates.crt`. A target that keeps its bundle elsewhere
falls through to step 5, so the package needs that file.

On Windows, libgnutls reads the Windows certificate store. v0.1.5's gnustep-base
also always loads `GSTLS/ca-certificates.crt`, alongside the store rather than
only when the store fails, because Windows adds many roots to its store only
when its own software first needs them. The v0.1.5 Windows toolchain's file is
Mozilla's set as MSYS2 packages it (121 authorities, dated 2026-08-16), at
`lib/GNUstep/Libraries/gnustep-base/Versions/1.31/Resources/GSTLS/`.
gnustep-base's older file is a personal list with expired entries; ObjcMarkdown
0.2.6's MSI carries 180 of them. So rebuild Windows packages with v0.1.5, and
stage that folder there too.

To keep step 5 working, stage gnustep-base's `Resources/GSTLS` folder with
the rest of its resources. A stage script that copies the whole system
`Library`, as `examples/downstream/gnustep-apps/stage-app.sh` does, already
includes it, and so does a Windows stage that copies all of
`clang64/lib/GNUstep`. To use a bundle of your own, ship it and set `GS_TLS_CA_FILE` to
it under `launch.env`.

Set `validation.fetchesHttps: true` for an app that does this without
`updates.enabled`. AppImage and MSI validation then warn when the package has
neither `GSTLS/ca-certificates.crt` nor one of the settings above. It's a
warning, not an error, because the target's system store may be enough.

## Release Baseline

Release notes should identify the known-good `gnustep-cli-new` release manifest
used by the packager release. The current baseline is:

```text
https://github.com/danjboyd/gnustep-cli-new/releases/download/v0.1.8/release-manifest.json
```

## What each toolchain release ships

The GNUstep an app compiles against depends on the platform as well as the
gnustep-cli-new release. The version number alone can mislead. Each Linux
toolchain is built from upstream source at pinned commits, usually ahead of the
last release. The Windows toolchain installs MSYS2's packaged release. Both can
report the same gnustep-base version and still expose different API.

Read from the published artifacts on 2026-11-17:

| Release | Target | gnustep-base | gnustep-gui | gnustep-make | libobjc2 | Built from |
| --- | --- | --- | --- | --- | --- | --- |
| v0.1.7, v0.1.8 | `linux-amd64-clang` | 1.31.1 | 0.32.0 | 2.9.3 | 2.2.0 | source: libs-base `d898f703`, libs-gui `7892137b`, libs-back `bf3b3ced`, libobjc2 `b67709ad` |
| v0.1.7, v0.1.8 | `windows-amd64-msys2-clang64` | 1.31.1 | 0.32.0 | 2.9.3 | 2.2.0 | MSYS2 CLANG64 packages (release headers) |

The difference shows up as compile errors that happen only on Windows. For
example, `+[NSData dataWithContentsOfFile:options:error:]` is declared in the
Linux toolchain's headers (libs-base master) but not in the Windows ones
(1.31.1). An app developed on Linux that calls it builds there and fails in the
MSI build with "no known class method for selector". Until the two converge,
code that has to build on Windows should stick to API that the 1.31.1 release
headers declare.

Each run also reports what it got. The reusable workflow's "Report GNUstep
Toolchain Versions" step prints a line such as `gnustep-base 1.31.1,
gnustep-gui 0.32.0, gnustep-make 2.9.3, libobjc2 2.2.0 (packaged release
headers)` and adds it to the job summary. It writes
`<logRoot>/gnustep-cli-new/toolchain-versions.json`, and the provenance sidecar
records the same values under `gnustepVersions`.
