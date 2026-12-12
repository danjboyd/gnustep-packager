# AppImage Metadata Mapping

## Purpose
This document maps the shared manifest model onto the AppImage-specific
metadata emitted by the backend.

## Desktop Entry
The generated desktop entry maps:

- `package.displayName` to `Name`
- `package.summary` or `package.description` to `Comment`
- `package.homepage` to `X-AppImage-Homepage`
- `package.name` to `X-AppImage-Name`
- `package.version` to `X-AppImage-Version`
- `integrations.categories` to `Categories`
- generated MIME types to `MimeType`
- `backends.appimage.desktopEntryName` to the emitted `.desktop` filename
- `backends.appimage.startupWMClass` to `StartupWMClass`; by default the
  launch entry's file name (`launch.entryRelativePath`), which is the
  window class a GNUstep app sets (its process name)

`StartupWMClass` lets GNOME's dash, dash-to-dock and other docks match the
running window to the desktop entry, so they show its icon and name. Without
it they match only a desktop file named after the window class, and AppImage
integrators such as Gear Lever install the entry under a name of their own.

The backend writes the desktop file to both:
- `AppDir/usr/share/applications/<desktopEntryName>`
- `AppDir/<desktopEntryName>`

## Icons
`backends.appimage.iconRelativePath` points to the staged `.png` icon. The
backend copies it to:

- `AppDir/usr/share/icons/hicolor/256x256/apps/<icon-name>.png`
- `AppDir/<icon-name>.png`
- `AppDir/.DirIcon`

`<icon-name>` is derived from the desktop entry base name.

## MIME Associations
Extension associations in `integrations.fileAssociations` become generated MIME
types of the form:

- `application/x-<package-name>-<extension>`

The backend emits a shared-mime-info package under:

- `AppDir/usr/share/mime/packages/<normalized-package-id>.xml`

Those generated MIME types are also added to the desktop entry.

Applications without file associations are supported: with an empty
`integrations.fileAssociations`, the backend writes no MIME package, omits
`MimeType` from the desktop entry, and uses `Exec=AppRun` without `%F`.
Consumers should not declare placeholder extensions to get a package.

## URL Schemes
Each `integrations.urlSchemes` entry adds `x-scheme-handler/<scheme>` to the
desktop entry's `MimeType`, and nothing to the MIME package. `Exec` is then
`AppRun %u`, or `AppRun %U` when there are file associations too; with `%U`
files arrive as `file:` URLs, which AppRun turns back into paths.

## Compliance and Diagnostics
Shared compliance entries map to:

- bundled notice validation against staged notice files
- `AppDir/usr/<metadataRoot>/THIRD-PARTY-NOTICES.txt`

Package outputs also include:

- `<artifact-base>.metadata.json`
- `<artifact-base>.diagnostics.txt`
