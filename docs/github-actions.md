# GitHub Actions

## Reusable Workflow
The repo now exposes a reusable workflow:

- `.github/workflows/package-gnustep-app.yml`

Downstream repos can call it without copying packaging logic. The reusable
workflow still delegates packaging to `scripts/run-packaging-pipeline.ps1`, but
it now lets callers control runner selection, host setup, and app-specific
prerequisites.

For Windows/MSI and Linux/AppImage jobs with default host setup enabled, the
workflow uses `gnustep-cli-new` as the standard GNUstep toolchain bootstrap path
before it starts the shared packaging pipeline.

## Runner Selection
Default runner JSON arrays:

- `runs-on-msi`: `["windows-latest"]`
- `runs-on-appimage`: `["ubuntu-24.04"]`
- `runs-on-dmg`: `["macos-latest"]`

Callers may override either input with a different JSON array, for example:

- `["self-hosted","linux","gnustep-clang"]`

### AppImage Runner Image
`runs-on-appimage` defaults to a pinned image, `ubuntu-24.04`, not
`ubuntu-latest`. This matters for two reasons:

- An AppImage only runs on hosts whose glibc is at least as new as the one it
  was built against. Building on a newer image raises that floor and drops
  older distributions.
- The default host setup bootstraps the toolchain from `gnustep-cli-new`, whose
  Linux artifacts are published for specific Ubuntu releases.

So when GitHub moves `ubuntu-latest` to a new release, your AppImages don't
change. To build on a newer image, opt in explicitly:

```yaml
    with:
      runs-on-appimage: '["ubuntu-latest"]'   # follow GitHub's current image
```

or name a specific newer hosted image label the same way.

Before switching, confirm that `gnustep-cli-new` supports that release (or
use `container-appimage` / `skip-default-host-setup` with your own toolchain),
and check that the resulting glibc floor is acceptable for the distributions
you support. A job that builds inside `container-appimage` takes its glibc
from the container image, not from the runner.

### aarch64 (arm64) AppImages
An aarch64 AppImage is built on an aarch64 runner (`backends.appimage.architecture`
defaults to the build host's). gnustep-cli-new's Debian arm64 toolchain links
ICU 76 (glibc 2.41), and the stock `ubuntu-24.04-arm` image has ICU 74. v0.1.8
also publishes an Ubuntu 24.04 arm64 toolchain, which this repo's CI hasn't
tried. So build in a `debian:trixie` container on
the arm runner:

```yaml
    with:
      backend: appimage
      runs-on-appimage: '["ubuntu-24.04-arm"]'
      container-appimage: debian:trixie
```

The workflow sets up a plain Debian or Ubuntu container itself. When the image
has no `pwsh`, a first step installs PowerShell 7.4.6 for the image's
architecture, `git`, the distribution's ICU and the AppImage tools, and the apt
step then runs without `sudo`. The default host setup (manifest apt packages,
gnustep-cli-new bootstrap) runs as usual inside it. `appimage-clean-smoke-image`
needs Docker, which a container job doesn't have. Run the clean-host smoke in a
separate job on the bare arm runner instead.

Proven with the Gorm example (gnustep-apps). It built in this setup, and the
AppImage runs on clean arm64 `ubuntu:24.04` and `fedora:42`. Its bundled
binaries need glibc 2.39, so Ubuntu 24.04 is the oldest Ubuntu it runs on.

## Default Host Setup
When `skip-default-host-setup` is `false`, the workflow provisions a documented
baseline per backend, resolves the manifest, and then merges manifest-declared
host dependency packages with any additive workflow inputs.

Default MSI MSYS2 bootstrap baseline:

- `curl`
- `tar`
- `gzip`

Manifest-declared Windows host packages under
`hostDependencies.windows.msys2Packages` are installed into the bootstrap shell
automatically. The reusable workflow then runs `gnustep-cli-new` setup and smoke
validation before MSI packaging. After setup, each CLANG64 package among them
(`mingw-w64-clang-x86_64-*`) is also laid over the `gnustep-cli-new`
toolchain. An app built with `gnustep build` runs inside the toolchain's own
MSYS2 runtime, whose pkg-config searches only the toolchain, and the MSI stages
that runtime. Without the overlay, such a library was installed but not found.
Each named package is laid over the toolchain together with the CLANG64
packages it depends on. The list comes from `pacman -Qi` in the bootstrap shell,
where setup-msys2 already installed them, and each one is logged with the
package that needed it. A package the toolchain already carries (any of its
files is there) is left alone, because the toolchain's GNUstep was built against
its own copy. That usually covers the C++ runtime and other common libraries.
Only x86_64 CLANG64 packages qualify, matching the toolchain. Shell tools such as `make` stay in the
bootstrap shell. The `msys2-packages` input remains available as
an additive override or temporary escape hatch while default host setup is
enabled.

Hosted Windows release packaging should use this default path as the required
regression gate. Do not add separate hosted-runner steps that install
`mingw-w64-clang-x86_64-gnustep-*` packages directly; those bypass the
supported `gnustep-cli-new` evidence path. If the bootstrap smoke fails, the job
must stop before build, stage, package, signing, or upload.

Default AppImage host packages:

- `ca-certificates`
- `curl`
- `tar`
- `gzip`
- `squashfs-tools`
- `desktop-file-utils`

Manifest-declared Linux host packages under `hostDependencies.linux.aptPackages`
are added automatically. Override or extend that list through
`appimage-apt-packages`, or set
`skip-default-host-setup: true` on a pre-provisioned self-hosted runner.

Instead of a pre-provisioned runner, the AppImage job can run in a container
image that already holds the GNUstep toolchain: pass it as
`container-appimage` (for example `ghcr.io/owner/app-ci@sha256:...`, pinned
by digest) together with `skip-default-host-setup: true`. The image must
provide PowerShell (`pwsh`), `git`, and the AppImage tools
(`squashfs-tools`, `desktop-file-utils`, `file`, `zsync`); `appimagetool`
is bootstrapped and run with `APPIMAGE_EXTRACT_AND_RUN`, so FUSE isn't
needed. A GHCR image gets the workflow's token as its registry login, so a
private package of the calling repository can be pulled; images from other
registries must be public. A smoke test that opens a window needs a display:
start Xvfb in `preflight-command` and export `DISPLAY` through
`$GITHUB_ENV`.

After installing backend host prerequisites, the default MSI and AppImage paths
run the repo-owned `scripts/ci/gnustep-cli-new-bootstrap-smoke.sh` script. That
smoke downloads the selected bootstrap script, runs `gnustep-bootstrap.sh
--json --yes setup`, records `gnustep --version`, runs `gnustep doctor --json`,
generates a small `HelloPackager` CLI project, builds it, and runs it. The
workflow adds the selected `gnustep-cli-new` root to `PATH` for the downstream
build and stage commands.

When `skip-default-host-setup` is `true`, the workflow does not apply
`msys2-packages` or `appimage-apt-packages`. In that mode, app-specific host
packages should come from the manifest or from the caller's preflight logic so
the later shared verification step sees the same declared contract.

## Caller Preflight
The reusable workflow can run caller-owned host/bootstrap logic after checkout
and before manifest resolution through:

- `preflight-shell`
- `preflight-command`

Typical uses:

- clone or prepare extra packaging inputs
- run org-specific bootstrap commands
- verify a self-hosted GNUstep environment before packaging

## Inputs
Primary inputs:

- `manifest-path`
- `backend`
- `package-version`
- `packager-repository` (optional override; see Implementation Note)
- `packager-ref` (optional override; see Implementation Note)
- `runs-on-msi`
- `runs-on-appimage`
- `runs-on-dmg`
- `container-appimage`
- `skip-default-host-setup`
- `msys2-packages`
- `appimage-apt-packages`
- `gnustep-cli-manifest-url`
- `gnustep-cli-bootstrap-url`
- `gnustep-cli-bootstrap-sha256`
- `gnustep-cli-bootstrap-ps1-sha256`
- `gnustep-cli-root`
- `toolchain-variant`: `stock` (the default) or `patched`. See
  [gnustep-cli-new-integration.md](gnustep-cli-new-integration.md#the-patched-windows-toolchain-toolchain-variant).
- `preflight-shell`
- `preflight-command`
- `run-validation`
- `run-smoke`
- `upload-artifacts`
- `artifact-name`
- `artifact-retention-days`
- `upload-logs`
- `upload-logs-only`
- `log-retention-days`
- `sign-artifacts`
- `sign-timestamp-url`

The reusable workflow uploads package outputs exactly as the backend produced
them. When updates are enabled, that includes the generated `.update-feed.json`
sidecars and any AppImage `.zsync` outputs under the `-packages` artifact.
The workflow also uploads a dedicated `<artifact-name>-gnustep-cli-new`
diagnostic artifact containing the selected manifest, setup logs, doctor output,
and `gnustep-cli-new-blocker-report.md`.

To save Actions storage, set `upload-logs: failure`. The `-logs`,
`-gnustep-cli-new` and `-validation` artifacts are then uploaded only when the
job fails or is cancelled; `never` skips them, and `always` is the default.
`log-retention-days` sets how long those three are kept; by default they follow
`artifact-retention-days`. Neither input affects the `-packages` artifact.

`upload-artifacts: false` uploads nothing, logs included. For a trial build
that must not hand out its packages, add `upload-logs-only: true`: the three
diagnostic artifacts are then uploaded, as `upload-logs` says, and the packages
are not. The logs leave out `.AppImage`, `.msi` and `.dmg` files and the copies
that validation unpacks or mounts. They do hold build output and what the app
printed in the smoke run, which anyone can read in a public repository.

For hosted Windows MSI runs, keep that diagnostic artifact with release
candidate evidence. It is the handoff point for upstream issues because it
records `windows-msys2-clang64`, `MSYSTEM=CLANG64`, path conversion output,
command lookup, and the exact failed bootstrap command logs.

When the packaging pipeline fails, the workflow puts the cause on the run page.
It takes the newest log under `outputs.logRoot`, leaving out the gnustep-cli-new
diagnostics, and writes three things:
- the log's error lines and its last 40 lines, in the job summary;
- each compiler error (`file:line:col: error: ...`) as an error annotation;
- the log's path, so the full copy is easy to find in the `-logs` artifact.

That step only reports. It never changes whether the job passes.

## Secrets
Optional MSI signing secrets:

- `sign_pfx_base64`
- `sign_pfx_password`
- `sign_cert_sha1`

Optional DMG signing and notarization secrets, used with `backend: dmg` and
`sign-artifacts: true`:

- `macos_certificate_p12`: a Developer ID Application certificate, base64 `.p12`
- `macos_certificate_password`
- `notary_apple_id`, `notary_team_id`, `notary_app_password`: when all three
  are set, a `notarytool` keychain profile is stored and its name exported in
  the variable `backends.dmg.notarization.keychainProfileEnvVar` names

The manifest's `backends.dmg.signing.identity` and `notarization` settings
still decide how the DMG is signed and whether it is notarized; see
[dmg-backend.md](dmg-backend.md).

## Example

```yaml
jobs:
  package-windows:
    uses: danjboyd/gnustep-packager/.github/workflows/package-gnustep-app.yml@v0.1.37
    with:
      manifest-path: packaging/package.manifest.json
      backend: msi
      gnustep-cli-manifest-url: https://github.com/danjboyd/gnustep-cli-new/releases/download/v0.1.8/release-manifest.json
      run-validation: true
      run-smoke: true
      artifact-name: my-app-windows
    secrets:
      sign_pfx_base64: ${{ secrets.WINDOWS_SIGN_PFX_BASE64 }}
      sign_pfx_password: ${{ secrets.WINDOWS_SIGN_PFX_PASSWORD }}

  package-linux:
    uses: danjboyd/gnustep-packager/.github/workflows/package-gnustep-app.yml@v0.1.37
    with:
      manifest-path: packaging/package.manifest.json
      backend: appimage
      gnustep-cli-manifest-url: https://github.com/danjboyd/gnustep-cli-new/releases/download/v0.1.8/release-manifest.json
      run-validation: true
      run-smoke: true
      artifact-name: my-app-linux

  package-macos:
    uses: danjboyd/gnustep-packager/.github/workflows/package-gnustep-app.yml@v0.1.37
    with:
      manifest-path: packaging/package.manifest.json
      backend: dmg
      run-validation: true
      run-smoke: true
      sign-artifacts: true
      artifact-name: my-app-macos
    secrets:
      macos_certificate_p12: ${{ secrets.MACOS_CERTIFICATE_P12 }}
      macos_certificate_password: ${{ secrets.MACOS_CERTIFICATE_PASSWORD }}
      notary_apple_id: ${{ secrets.NOTARY_APPLE_ID }}
      notary_team_id: ${{ secrets.NOTARY_TEAM_ID }}
      notary_app_password: ${{ secrets.NOTARY_APP_PASSWORD }}
```

Advanced self-hosted AppImage example:

```yaml
jobs:
  package-linux:
    uses: danjboyd/gnustep-packager/.github/workflows/package-gnustep-app.yml@v0.1.37
    with:
      manifest-path: packaging/package.manifest.json
      backend: appimage
      runs-on-appimage: '["self-hosted","linux","gnustep-clang"]'
      skip-default-host-setup: true
      preflight-shell: bash
      preflight-command: ./packaging/ci/preflight-appimage.sh
      run-validation: true
      run-smoke: true
      artifact-name: my-app-linux
```

Advanced self-hosted Windows example:

```yaml
jobs:
  package-windows:
    uses: danjboyd/gnustep-packager/.github/workflows/package-gnustep-app.yml@v0.1.37
    with:
      manifest-path: packaging/package.manifest.json
      backend: msi
      runs-on-msi: '["self-hosted","windows","msys2-clang64"]'
      skip-default-host-setup: true
      preflight-shell: pwsh
      preflight-command: ./packaging/ci/preflight-msys2-clang64.ps1
      run-validation: true
      run-smoke: true
      artifact-name: my-app-windows
```

Self-hosted Windows preflight should verify that `gnustep` resolves to the
intended toolchain and that any app-specific MSYS2 packages are present. Keep
those packages in `hostDependencies.windows.msys2Packages` so local preflight,
remote validation, and CI describe the same requirement.

## Implementation Note
The reusable workflow checks out:

- the caller repository as the consumer repo
- this repo as the packager toolchain

When `packager-repository` and `packager-ref` are both left empty, the workflow
checks out the exact packager commit that the caller's `uses:` line resolved to,
using `job.workflow_repository` and `job.workflow_sha`. It does not use
`github.workflow_ref`, which names the caller's workflow inside a
reusable-workflow call. Set both inputs only to test packager scripts from a
different repository or ref, or on GitHub Enterprise Server, where the
`job.workflow_*` properties are not available.

This fallback ships in `v0.1.1`. Callers pinned to `@v0.1.0`, which predates
it, must still pass both inputs.

Keeping the two checkouts separate means the consumer manifest and build
outputs stay in the caller repo while the packaging logic stays centralized
here. Caller preflight commands run in
that checked-out workspace before the workflow resolves outputs or invokes the
shared packaging pipeline.

When default host setup is enabled, the workflow also passes
`-InstallHostDependencies` into the shared pipeline wrapper so manifest-driven
host preflight can repair missing app-specific packages before build starts.
On self-hosted runs with `skip-default-host-setup: true`, manifest-driven host
preflight still runs, but it verifies dependencies instead of installing them
automatically. The workflow now emits a host-setup policy summary during
manifest resolution so the logs state whether the run is in install-and-verify
or verify-only mode.

The `gnustep-cli-manifest-url`, `gnustep-cli-bootstrap-url`, and
`gnustep-cli-root` inputs exist so CI can test a new upstream manifest or
bootstrap commit without editing packager implementation files. The selected
values are recorded under the workflow log root in `gnustep-cli-new` logs. If
that supported bootstrap path fails, treat it as an upstream blocker unless the
failure is clearly in downstream app build/stage commands or packager
transform/validation code. The generated `gnustep-cli-new-blocker-report.md`
file is intended to be copied into the upstream issue body.

The workflow checks the downloaded bootstrap script against
`gnustep-cli-bootstrap-sha256` (`gnustep-bootstrap.sh`, AppImage) or
`gnustep-cli-bootstrap-ps1-sha256` (`gnustep-bootstrap.ps1`, MSI) before it
runs it. Both default to the digests of the default bootstrap URL's release.
When you override `gnustep-cli-bootstrap-url`, set the matching digest, or
pass an empty string to skip the check while testing an unreleased bootstrap.

## Release Publishing Follow-On
The reusable workflow stops at packaging, validation, and artifact upload.

For updater-enabled apps, add a downstream release job that:

1. downloads the `-packages` artifacts
2. signs every asset in the generated `.update-feed.json` files; apps refuse an
   update without the signatures
3. publishes `.msi`, `.AppImage`, and `.zsync` outputs to GitHub Releases
4. copies the signed `.update-feed.json` files to stable feed URLs such as
   `updates/windows/stable.json` and `updates/linux/stable.json`
5. deploys those feed URLs through GitHub Pages or another static host

See:

- [updater-release-publishing.md](updater-release-publishing.md)
- `examples/downstream/package-release-with-updates.yml`
