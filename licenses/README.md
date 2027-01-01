# Licence texts of other projects

`msys2/<package>/` has the licence files of MSYS2 packages that install none of
their own. The MSI backend puts them in a package that bundles the library
(see [docs/compliance-notices.md](../docs/compliance-notices.md)). They are
unchanged copies from each project's source release; `versions.json` says which.

`gnustep/<project>/` has those of the GNUstep projects, libobjc2 and libdispatch
at the commits in its `versions.json`. gnustep-cli-new's Linux toolchains build
these libraries and ship no licence files, so the AppImage backend uses these.

They cover the bundled libraries, not gnustep-packager itself.
