# Updater Release Publishing

## Goal
Publish signed MSI and AppImage artifacts to GitHub in a way that the packaged
updater can consume with stable feed URLs.

The runtime updater does not query GitHub directly. It reads the packaged feed
URL, and that feed URL should always point at a current JSON document for the
selected channel.

## Package Outputs To Publish
For each release build, keep:

- the distributable package itself
  - `.msi`
  - `.AppImage`
- package diagnostics sidecars when useful
  - `.metadata.json`
  - `.diagnostics.txt`
- the app icon, `.icon.png`, which the feed's `package.icon.url` links
- updater sidecars
  - `.update-feed.json`
  - `.AppImage.zsync` for AppImage releases

The generated feed sidecar already contains:

- package identity
- resolved release tag
- release notes URL
- asset download URL
- asset SHA-256
- backend-specific metadata such as `msiVersion` or AppImage `updateInformation`

It isn't signed yet. That is your release job's part.

## Signing The Feed
Every asset in a published feed needs two Ed25519 signatures, made with the
private half of the manifest's `updates.publicEDKey`:

- `edSignature`, over the asset file's bytes
- `versionSignature`, over the package id, version, channel, platform and hash

An app refuses an update without them. gnustep-packager doesn't sign, so that
the private key stays a secret of your release job.
[update-feed-contract.md](update-feed-contract.md#feed-document) gives the exact
message, and [a test vector](update-feed-contract.md#test-vector) to check your
signing script against.

Sign after the last change to a file. Code-signing an MSI changes its bytes, so
it comes first.

## Recommended Publishing Model
Use two publication surfaces:

- GitHub Releases
  host the signed MSI and AppImage artifacts that users actually download
- GitHub Pages
  host the stable feed URLs consumed by the app at runtime

Example stable feed layout:

```text
https://example-org.github.io/my-gnustep-app/updates/windows/stable.json
https://example-org.github.io/my-gnustep-app/updates/linux/stable.json
```

The feed contents can still point back at GitHub Release asset URLs.

## Channel Rules
Keep channels separate on disk and in the manifest:

- `stable`
- `beta`
- `nightly`

Do not publish one mixed feed and expect the app to infer prerelease semantics
from tag names.

## AppImage Requirements
When `backends.appimage.updates.embedUpdateInformation` is enabled:

- publish the `.AppImage`
- publish the matching `.AppImage.zsync`
- keep the release asset names stable

That lets AppImage-native tools resolve the same release without app-specific
logic.

## GitHub Actions Shape
The recommended downstream flow is:

1. package Windows MSI with the reusable workflow
2. package Linux AppImage with the reusable workflow
3. download the uploaded package artifacts
4. sign every asset in the generated `.update-feed.json` files
5. publish the release assets to GitHub Releases
6. copy the signed `.update-feed.json` files to your stable feed URLs
7. deploy those feed URLs to GitHub Pages

An end-to-end example lives at:

- `examples/downstream/package-release-with-updates.yml`

## Publishing Example
The reusable workflow uploads three artifact groups:

- `<artifact-name>-packages`
- `<artifact-name>-logs`
- `<artifact-name>-validation`

The release job should download the `-packages` artifacts, then stage:

- `site/updates/windows/stable.json`
- `site/updates/linux/stable.json`
- release assets such as `.msi`, `.AppImage`, and `.zsync`

## Self-Hosted Updates
For an app that uses the `static-https-feed` provider
([settings](update-feed-contract.md#self-hosted-updates)), sign the feed, then
run this on the machine that holds the web server's folder:

```sh
pwsh scripts/publish-static-updates.ps1 -Feed dist/MyApp-1.2.3-x86_64.update-feed.json \
  -PublicEDKey "$PUBLIC_KEY" -SiteRoot /srv/updates -SiteUrl https://updates.example.invalid/
```

- It checks every file's size and SHA-256 and both signatures, and needs
  OpenSSL 3 for that. If any check fails, it writes nothing.
- It never replaces a published file with different bytes. A rebuilt release
  needs a new version.
- The feed goes in last, in one step, so a client sees the old feed or the new
  one. The old one stays beside it as `<feed>.previous`.
- `-CheckOnly` makes the checks and writes nothing.
- It doesn't upload, sign or contact a server.

Have the server send `Cache-Control: no-cache` for the feeds. The files under
a versioned folder never change, so they can be cached for as long as you like.

**Taking back a bad release:** publish the previous feed again with
`-AllowOlderFeed`. That only stops new installs of the bad version: the updater
never installs an older version, so people who already have it need the fix as
a new, higher version.

**Certificates:** use one from a public authority. The AppImage updater may
trust only the authorities in the app's bundled certificate file, not a private
one installed on the computer.

## Release Checklist
- The manifest `package.version` or release override matches the Git tag.
- MSI artifacts are signed before release publication.
- Every asset in the feeds has an `edSignature` and a `versionSignature`, and a
  copy of the app offers and installs the update from the signed feed.
- AppImage `.zsync` sidecars are published together with the `.AppImage`.
- The stable feed URLs point at the newest channel document.
- The feed URLs configured in the manifest match the actual published Pages
  URLs.

Related docs:

- [github-actions.md](github-actions.md)
- [versioning-release.md](versioning-release.md)
- [update-feed-contract.md](update-feed-contract.md)
