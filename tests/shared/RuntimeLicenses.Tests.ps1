Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Describe "Licence texts of runtime libraries" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\\.."))
    . (Join-Path $script:repoRoot "scripts\\lib\\core.ps1")

    function New-GpLicenseTestFile {
      param([string]$Path, [string]$Text)
      Ensure-GpDirectory -Path (Split-Path -Parent $Path) | Out-Null
      [System.IO.File]::WriteAllText($Path, $Text)
    }

    # A package as pacman's database records it.
    function New-GpLicenseTestPackage {
      param([string]$Root, [string]$Name, [string]$Version, [string[]]$Files, [string]$Extra = "")
      $directory = Join-Path $Root "var/lib/pacman/local/$Name-$Version"
      New-GpLicenseTestFile -Path (Join-Path $directory "desc") -Text "%NAME%`n$Name`n`n%VERSION%`n$Version`n`n$Extra"
      New-GpLicenseTestFile -Path (Join-Path $directory "files") -Text ("%FILES%`nclang64/`nclang64/bin/`n" + [string]::Join("`n", $Files) + "`n`n%BACKUP%`netc/a.conf`tabc`n")
    }
  }

  BeforeEach {
    $script:root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-licences-" + [guid]::NewGuid().ToString("N"))
    $script:package = Join-Path $script:root "package"
    $script:system = Join-Path $script:root "system"
  }

  AfterEach {
    Remove-Item -Recurse -Force -LiteralPath $script:root -ErrorAction SilentlyContinue
  }

  It "takes them from the MSYS2 package that owns each DLL" {
    $clang = Join-Path $script:system "clang64"
    foreach ($name in @("libcairo-2.dll", "libgmp-10.dll", "libsilent-1.dll")) {
      New-GpLicenseTestFile -Path (Join-Path $clang "bin/$name") -Text "installed $name"
      New-GpLicenseTestFile -Path (Join-Path $script:package "runtime/bin/$name") -Text "installed $name"
    }
    New-GpLicenseTestFile -Path (Join-Path $clang "share/licenses/cairo/COPYING") -Text "cairo terms"
    New-GpLicenseTestFile -Path (Join-Path $clang "share/licenses/cairo/extra/COPYING") -Text "cairo extra terms"
    New-GpLicenseTestFile -Path (Join-Path $clang "share/doc/gmp/COPYING.LESSER") -Text "gmp terms"
    New-GpLicenseTestFile -Path (Join-Path $clang "share/licenses/zlib/LICENSE") -Text "zlib terms"
    # The same name as an installed DLL, but another build of it.
    New-GpLicenseTestFile -Path (Join-Path $clang "bin/zlib1.dll") -Text "installed zlib1.dll"
    New-GpLicenseTestFile -Path (Join-Path $script:package "runtime/bin/zlib1.dll") -Text "the app's own build"
    # No package has these; the first is covered by a declared notice.
    New-GpLicenseTestFile -Path (Join-Path $script:package "runtime/bin/WinUITheme.dll") -Text "a theme"
    New-GpLicenseTestFile -Path (Join-Path $script:package "runtime/bin/libown-1.dll") -Text "the app's own library"
    New-GpLicenseTestPackage -Root $script:system -Name "clang-cairo" -Version "1.18.4-4" -Extra "%BASE%`nmingw-w64-cairo`n`n%URL%`nhttps://cairographics.org/`n`n%LICENSE%`nspdx:LGPL-2.1-or-later OR MPL-1.1`n" -Files @("clang64/bin/libcairo-2.dll", "clang64/share/licenses/cairo/", "clang64/share/licenses/cairo/COPYING", "clang64/share/licenses/cairo/extra/COPYING")
    New-GpLicenseTestPackage -Root $script:system -Name "clang-gmp" -Version "6.3.0-2" -Extra "%URL%`n`n%LICENSE%`nLGPL3`nGPL`n" -Files @("clang64/bin/libgmp-10.dll", "clang64/share/doc/gmp/COPYING.LESSER", "clang64/share/doc/gmp/manual.txt")
    New-GpLicenseTestPackage -Root $script:system -Name "clang-silent" -Version "1-1" -Files @("clang64/bin/libsilent-1.dll")
    New-GpLicenseTestPackage -Root $script:system -Name "clang-zlib" -Version "1.4-4" -Files @("clang64/bin/zlib1.dll", "clang64/share/licenses/zlib/LICENSE")
    New-GpLicenseTestPackage -Root $script:system -Name "clang-unused" -Version "1-1" -Files @("clang64/bin/libunused.dll", "clang64/share/licenses/unused/COPYING")
    Mock Get-GpMsys2PacmanPath { Join-Path $script:system "usr/bin/pacman.exe" }

    $result = Copy-GpRuntimeLibraryLicenses -PackageRoot $script:package -LicenseDirectory "metadata/licenses" -Platform "windows" -ToolchainRoot "" -DeclaredEntries @([pscustomobject]@{ Name = "WinUITheme theme"; StageRelativePath = "metadata/licenses/WinUITheme.txt"; Libraries = [string[]]@() })

    @($result.Entries).Name | Should -Be @("clang-cairo", "clang-gmp", "clang-zlib")
    $result.Entries[0].Version | Should -Be "1.18.4-4"
    $result.Entries[0].License | Should -Be "LGPL-2.1-or-later OR MPL-1.1"
    $result.Entries[0].Homepage | Should -Be "https://cairographics.org/"
    $result.Entries[0].StageRelativePath | Should -Be "metadata/licenses/runtime/clang-cairo"
    $result.Entries[1].License | Should -Be "LGPL3, GPL"
    $result.Entries[1].Homepage | Should -BeNullOrEmpty
    $licences = Join-Path $script:package "metadata/licenses/runtime"
    Get-Content -Raw (Join-Path $licences "clang-cairo/COPYING") | Should -Be "cairo terms"
    Get-Content -Raw (Join-Path $licences "clang-cairo/extra/COPYING") | Should -Be "cairo extra terms"
    Get-Content -Raw (Join-Path $licences "clang-gmp/COPYING.LESSER") | Should -Be "gmp terms"
    Get-Content -Raw (Join-Path $licences "clang-zlib/LICENSE") | Should -Be "zlib terms"
    $result.Entries[2].Version | Should -BeNullOrEmpty
    $result.Entries[2].Source | Should -Match "zlib1.dll.*version 1.4-4, which may differ"
    $sources = @{}
    foreach ($library in $result.Libraries) { $sources[$library.path] = $library }
    $sources.Count | Should -Be 6
    $sources["runtime/bin/libcairo-2.dll"].sourcePackage | Should -Be "mingw-w64-cairo"
    $sources["runtime/bin/libcairo-2.dll"].sourceVersion | Should -Be "1.18.4-4"
    $sources["runtime/bin/zlib1.dll"].package | Should -BeNullOrEmpty -Because "the installed zlib is another build"
    @(Get-ChildItem -LiteralPath $licences).Name | Sort-Object | Should -Be @("clang-cairo", "clang-gmp", "clang-zlib")
    $result.Missing | Should -Be @("libown-1.dll")
    $result.WithoutText | Should -Be @("libsilent-1.dll")
    Get-GpMissingLicenseWarning -Missing $result.Missing -WithoutText $result.WithoutText |
      Should -Match "2 runtime libraries.*No package was found for: libown-1\.dll\. .*no licence file: libsilent-1\.dll\."
  }

  It "records which toolchain libraries are MSYS2's own unchanged builds" {
    $toolchain = Join-Path $script:root "toolchain"
    $ci = "%PACKAGER%`nCI (https://github.com/msys2/msys2-autobuild/actions/runs/1/job/2)`n"
    # libstock is as MSYS2 built it. A patched libcarried replaced MSYS2's, which
    # pacman's database doesn't show. librebuilt is someone else's package.
    foreach ($case in @(
        @{ Name = "stock"; Recorded = "stock"; Extra = $ci }
        @{ Name = "older"; Recorded = "older"; Extra = "%PACKAGER%`nCI (msys2/msys2-autobuild/1a2b3c4d/123)`n" }
        @{ Name = "carried"; Recorded = "MSYS2's build"; Extra = $ci }
        @{ Name = "rebuilt"; Recorded = "rebuilt"; Extra = "%PACKAGER%`nUnknown Packager`n" }
        @{ Name = "unlisted"; Recorded = $null; Extra = $ci }
      )) {
      $file = "lib$($case.Name).dll"
      New-GpLicenseTestFile -Path (Join-Path $toolchain "clang64/bin/$file") -Text $case.Name
      New-GpLicenseTestFile -Path (Join-Path $script:package "runtime/bin/$file") -Text $case.Name
      New-GpLicenseTestPackage -Root $toolchain -Name "clang-$($case.Name)" -Version "1-1" -Extra $case.Extra -Files @("clang64/bin/$file")
      if ($null -ne $case.Recorded) {
        $hash = [System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($case.Recorded))).ToLowerInvariant()
        $stream = [System.IO.Compression.GZipStream]::new([System.IO.File]::Create((Join-Path $toolchain "var/lib/pacman/local/clang-$($case.Name)-1-1/mtree")), [System.IO.Compression.CompressionMode]::Compress)
        $bytes = [System.Text.Encoding]::UTF8.GetBytes("#mtree`n/set type=file uid=1 gid=1 mode=644`n./clang64/bin/$file time=1.0 size=5 sha256digest=$hash`n")
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Dispose()
      }
    }
    Mock Get-GpMsys2PacmanPath { $null }

    $result = Copy-GpRuntimeLibraryLicenses -PackageRoot $script:package -LicenseDirectory "licenses" -Platform "windows" -ToolchainRoot $toolchain

    $builds = @{}
    foreach ($library in $result.Libraries) { $builds[$library.package] = $library.msys2Build }
    $builds["clang-stock"] | Should -BeTrue
    $builds["clang-older"] | Should -BeTrue
    foreach ($name in @("clang-carried", "clang-rebuilt", "clang-unlisted")) {
      $builds[$name] | Should -BeOfType [bool] -Because $name
      $builds[$name] | Should -BeFalse -Because $name
    }
  }

  It "takes them from the toolchain's packages when MSYS2 has none of them installed" {
    # As on a build machine that gets its whole runtime from gnustep-cli-new.
    $toolchain = Join-Path $script:root "toolchain"
    foreach ($name in @("libpng16-16.dll", "libicudt78.dll", "libgnutls-30.dll", "libgif-7.dll")) {
      New-GpLicenseTestFile -Path (Join-Path $toolchain "clang64/bin/$name") -Text "toolchain $name"
      New-GpLicenseTestFile -Path (Join-Path $script:package "runtime/bin/$name") -Text "toolchain $name"
    }
    New-GpLicenseTestFile -Path (Join-Path $toolchain "clang64/share/licenses/libpng/LICENSE") -Text "toolchain libpng terms"
    New-GpLicenseTestFile -Path (Join-Path $toolchain "clang64/share/icu/78.3/LICENSE") -Text "icu terms"
    New-GpLicenseTestPackage -Root $toolchain -Name "clang-libpng" -Version "1.6.59-1" -Files @("clang64/bin/libpng16-16.dll", "clang64/share/licenses/libpng/LICENSE")
    New-GpLicenseTestPackage -Root $toolchain -Name "clang-icu" -Version "78.3-4" -Files @("clang64/bin/libicudt78.dll", "clang64/share/icu/78.3/LICENSE", "clang64/share/icu/78.3/install-sh")
    New-GpLicenseTestPackage -Root $toolchain -Name "clang-gnutls" -Version "3.8.13-3" -Files @("clang64/bin/libgnutls-30.dll")
    New-GpLicenseTestPackage -Root $toolchain -Name "clang-giflib" -Version "6.1.3-1" -Files @("clang64/bin/libgif-7.dll")
    # Another version is installed, and that one has a licence file.
    New-GpLicenseTestFile -Path (Join-Path $script:system "clang64/bin/libgif-7.dll") -Text "installed giflib"
    New-GpLicenseTestFile -Path (Join-Path $script:system "clang64/share/licenses/giflib/COPYING") -Text "giflib terms"
    New-GpLicenseTestPackage -Root $script:system -Name "clang-giflib" -Version "6.1.4-1" -Files @("clang64/bin/libgif-7.dll", "clang64/share/licenses/giflib/COPYING")
    Mock Get-GpMsys2PacmanPath { Join-Path $script:system "usr/bin/pacman.exe" }

    $result = Copy-GpRuntimeLibraryLicenses -PackageRoot $script:package -LicenseDirectory "licenses" -Platform "windows" -ToolchainRoot $toolchain

    @($result.Entries).Name | Should -Be @("clang-giflib", "clang-icu", "clang-libpng")
    $result.Entries[0].Version | Should -BeNullOrEmpty
    $result.Entries[0].Source | Should -Match "version 6.1.4-1, which may differ"
    $result.Entries[2].Version | Should -Be "1.6.59-1"
    $result.Entries[2].Source | Should -Match "^GNUstep toolchain"
    $licences = Join-Path $script:package "licenses/runtime"
    Get-Content -Raw (Join-Path $licences "clang-giflib/COPYING") | Should -Be "giflib terms"
    Get-Content -Raw (Join-Path $licences "clang-icu/LICENSE") | Should -Be "icu terms"
    Get-Content -Raw (Join-Path $licences "clang-libpng/LICENSE") | Should -Be "toolchain libpng terms"
    @($result.Missing).Count | Should -Be 0
    $result.WithoutText | Should -Be @("libgnutls-30.dll")
  }

  It "uses this repository's copy for an MSYS2 package known to ship no licence files" {
    foreach ($name in @("libgnutls-30.dll", "libsilent-1.dll")) {
      New-GpLicenseTestFile -Path (Join-Path $script:system "clang64/bin/$name") -Text "installed $name"
      New-GpLicenseTestFile -Path (Join-Path $script:package "runtime/bin/$name") -Text "installed $name"
    }
    New-GpLicenseTestPackage -Root $script:system -Name "mingw-w64-clang-x86_64-gnutls" -Version "3.8.13-3" -Files @("clang64/bin/libgnutls-30.dll")
    New-GpLicenseTestPackage -Root $script:system -Name "mingw-w64-clang-x86_64-silent" -Version "1-1" -Files @("clang64/bin/libsilent-1.dll")
    Mock Get-GpMsys2PacmanPath { Join-Path $script:system "usr/bin/pacman.exe" }

    $result = Copy-GpRuntimeLibraryLicenses -PackageRoot $script:package -LicenseDirectory "licenses" -Platform "windows" -ToolchainRoot ""

    @($result.Entries).Name | Should -Be @("mingw-w64-clang-x86_64-gnutls")
    $result.Entries[0].Version | Should -Be "3.8.13-3"
    $result.Entries[0].Source | Should -Match "libgnutls-30.dll\. MSYS2's package has no licence texts; these are from the project's [0-9.]+ source release"
    $supplied = Join-Path $script:repoRoot "licenses/msys2/gnutls"
    $copied = Join-Path $script:package "licenses/runtime/mingw-w64-clang-x86_64-gnutls"
    @(Get-ChildItem -LiteralPath $copied).Name | Sort-Object | Should -Be @("COPYING", "COPYING.LESSERv2")
    foreach ($name in @("COPYING", "COPYING.LESSERv2")) {
      (Get-FileHash -LiteralPath (Join-Path $copied $name)).Hash | Should -Be (Get-FileHash -LiteralPath (Join-Path $supplied $name)).Hash
    }
    $result.WithoutText | Should -Be @("libsilent-1.dll")
  }

  It "has a source version for each package whose licence files it carries" {
    foreach ($folder in @("licenses/msys2", "licenses/gnustep")) {
      $folder = Join-Path $script:repoRoot $folder
      $versions = Get-Content -Raw -LiteralPath (Join-Path $folder "versions.json") | ConvertFrom-Json -AsHashtable
      @($versions.Keys | Sort-Object) | Should -Be @(Get-ChildItem -LiteralPath $folder -Directory | ForEach-Object { $_.Name } | Sort-Object)
    }
  }

  It "leaves the libraries a notice covers out of the warning" {
    foreach ($name in @("libobjc.so.4.6", "libdispatch.so", "libBlocksRuntime.so", "libgsperf.so.0", "libGPUpdaterUI.so.0.1", "libdispatcher.so.1")) {
      New-GpLicenseTestFile -Path (Join-Path $script:package "runtime/lib/$name") -Text $name
    }
    Mock Get-Command { $null } -ParameterFilter { $Name -eq "dpkg" }
    $declared = @(
      [pscustomobject]@{ Name = "Grand Central Dispatch"; StageRelativePath = "licenses/swift.txt"; Libraries = [string[]]@("libdispatch.so", "libBlocksRuntime", "libgsperf.so.0") }
      [pscustomobject]@{ Name = "libobjc.so.4"; StageRelativePath = $null; Libraries = [string[]]@() }
      [pscustomobject]@{ Name = "Updater"; StageRelativePath = "licenses/libGPUpdaterUI.txt"; Libraries = [string[]]@() }
    )

    $result = Copy-GpRuntimeLibraryLicenses -PackageRoot $script:package -LicenseDirectory "licenses" -Platform "linux" -DeclaredEntries $declared

    $result.Missing | Should -Be @("libdispatcher.so.1")
  }

  It "takes them from the Debian package, with the common licences it refers to" -Skip:$IsWindows {
    $installed = Join-Path $script:system "usr/lib/libcairo.so.2.1"
    New-GpLicenseTestFile -Path $installed -Text "installed cairo"
    New-GpLicenseTestFile -Path (Join-Path $script:package "runtime/lib/libcairo.so.2.1") -Text "installed cairo"
    New-GpLicenseTestFile -Path (Join-Path $script:package "runtime/lib/libgnustep-base.so.1.31") -Text "from a toolchain"
    New-GpLicenseTestFile -Path (Join-Path $script:package "app/notes.so.txt") -Text "not a library"
    $docs = Join-Path $script:system "usr/share/doc"
    New-GpLicenseTestFile -Path (Join-Path $docs "libcairo2/copyright") -Text "See /usr/share/common-licenses/LGPL-2.1.`nand /usr/share/common-licenses/Absent"
    $common = Join-Path $script:system "usr/share/common-licenses"
    New-GpLicenseTestFile -Path (Join-Path $common "LGPL-2.1") -Text "LGPL text"
    New-GpLicenseTestFile -Path (Join-Path $common "GPL-3") -Text "GPL text"
    Mock Get-Command { "dpkg" } -ParameterFilter { $Name -eq "dpkg" }
    Mock Get-Command { $null }
    Mock Invoke-GpPackageQuery {
      if ($FilePath -eq "dpkg") {
        return @("diversion by glx from: /usr/lib/libcairo.so.2.1", "libcairo2:amd64: $installed")
      }
      return @("libcairo2:amd64|1.18.0-3+b1|https://cairographics.org/|cairo|1.18.0-3")
    }

    $result = Copy-GpRuntimeLibraryLicenses -PackageRoot $script:package -LicenseDirectory "metadata/licenses" -Platform "linux" -DocumentationRoot $docs -CommonLicenseRoot $common

    @($result.Entries).Name | Should -Be @("libcairo2")
    $result.Entries[0].Version | Should -Be "1.18.0-3+b1"
    $cairo, $base = @($result.Libraries)
    $cairo.path | Should -Be "runtime/lib/libcairo.so.2.1"
    $cairo.sha256 | Should -Be (Get-FileHash -LiteralPath $installed).Hash.ToLowerInvariant()
    @($cairo.origin, $cairo.package, $cairo.version, $cairo.sourcePackage, $cairo.sourceVersion) | Should -Be @("installed", "libcairo2", "1.18.0-3+b1", "cairo", "1.18.0-3")
    $base.path | Should -Be "runtime/lib/libgnustep-base.so.1.31"
    $base.sourcePackage | Should -BeNullOrEmpty
    $licences = Join-Path $script:package "metadata/licenses/runtime"
    Get-Content -Raw (Join-Path $licences "libcairo2/copyright") | Should -Match "LGPL-2.1"
    @(Get-ChildItem -LiteralPath (Join-Path $licences "common-licenses")).Name | Should -Be @("LGPL-2.1")
    $result.Missing | Should -Be @("libgnustep-base.so.1.31")
  }

  It "warns when the Debian package that owns a library has no copyright file" -Skip:$IsWindows {
    # GNUstep built and packaged locally, for example.
    $installed = Join-Path $script:system "usr/lib/libgnustep-gui.so.0.32"
    New-GpLicenseTestFile -Path $installed -Text "gui"
    New-GpLicenseTestFile -Path (Join-Path $script:package "runtime/lib/libgnustep-gui.so.0.32") -Text "gui"
    Mock Get-Command { "dpkg" } -ParameterFilter { $Name -eq "dpkg" }
    Mock Get-Command { $null }
    Mock Invoke-GpPackageQuery {
      if ($FilePath -eq "dpkg") {
        return @("gnustep-clang-libs-gui: $installed")
      }
      return @("gnustep-clang-libs-gui|0.32.0-1||gnustep-clang|0.32.0-1")
    }

    $result = Copy-GpRuntimeLibraryLicenses -PackageRoot $script:package -LicenseDirectory "licenses" -Platform "linux" -DocumentationRoot (Join-Path $script:system "usr/share/doc")

    @($result.Entries).Count | Should -Be 0
    @($result.Missing).Count | Should -Be 0
    $result.WithoutText | Should -Be @("libgnustep-gui.so.0.32")
    Get-GpMissingLicenseWarning -Missing $result.Missing -WithoutText $result.WithoutText |
      Should -Match "1 runtime library .*no licence file: libgnustep-gui\.so\.0\.32\."
  }

  It "finds a real library's licence with the host's dpkg" {
    if (-not $IsLinux -or -not (Get-Command dpkg -ErrorAction SilentlyContinue)) {
      Set-ItResult -Skipped -Because "it needs dpkg"
      return
    }
    $line = & dpkg -S "*/libz.so.1" 2>$null | Where-Object { $_ -match '^zlib1g(:[a-z0-9]+)?: ' } | Select-Object -First 1
    if (-not $line -or -not (Test-Path "/usr/share/doc/zlib1g/copyright")) {
      Set-ItResult -Skipped -Because "zlib1g, or its copyright file, isn't installed"
      return
    }
    $lib = Ensure-GpDirectory -Path (Join-Path $script:package "runtime/lib")
    # As a stage script does: the link's target, under the link's name.
    [System.IO.File]::WriteAllBytes((Join-Path $lib "libz.so.1"), [System.IO.File]::ReadAllBytes(($line -replace '^[^/]*: ', '')))

    $result = Copy-GpRuntimeLibraryLicenses -PackageRoot $script:package -LicenseDirectory "licenses" -Platform "linux"

    @($result.Entries).Name | Should -Be @("zlib1g")
    $result.Entries[0].Version | Should -Not -BeNullOrEmpty
    Test-Path (Join-Path $script:package "licenses/runtime/zlib1g/copyright") | Should -BeTrue
    @($result.Missing).Count | Should -Be 0
  }

  It "lists every library when there is no package database to ask" {
    New-GpLicenseTestFile -Path (Join-Path $script:package "runtime/bin/a.dll") -Text "a"
    Mock Get-GpMsys2PacmanPath { $null }
    $result = Copy-GpRuntimeLibraryLicenses -PackageRoot $script:package -LicenseDirectory "licenses" -Platform "windows" -ToolchainRoot (Join-Path $script:root "absent")
    @($result.Entries).Count | Should -Be 0
    $result.Missing | Should -Be @("a.dll")
    Get-GpMissingLicenseWarning -Missing $result.Missing | Should -Match "1 runtime library .*No package was found for: a\.dll\."
  }

  It "says nothing for a package without libraries" {
    New-GpLicenseTestFile -Path (Join-Path $script:package "app/readme.txt") -Text "a"
    $result = Copy-GpRuntimeLibraryLicenses -PackageRoot $script:package -LicenseDirectory "licenses" -Platform "windows"
    @($result.Entries).Count | Should -Be 0
    Get-GpMissingLicenseWarning -Missing $result.Missing | Should -BeNullOrEmpty
  }

  It "supplies the texts of the libraries a Linux toolchain built" {
    $toolchain = Join-Path $script:root "toolchain"
    New-GpLicenseTestFile -Path (Join-Path $toolchain "source-lock.json") -Text '{"components": [{"name": "libs-base", "revision": "abc123"}, {"name": "libs-back", "revision": "def456"}]}'
    New-GpLicenseTestFile -Path (Join-Path $toolchain "Local/Library/Libraries/libgnustep-base.so.1.31.1") -Text "base"
    New-GpLicenseTestFile -Path (Join-Path $toolchain "Local/Library/Bundles/libgnustep-back-032.bundle/libgnustep-back-032") -Text "back"
    New-GpLicenseTestFile -Path (Join-Path $toolchain "Local/Library/Libraries/libgnustep-gui.so.0.32.0") -Text "gui"
    New-GpLicenseTestFile -Path (Join-Path $toolchain "share/licenses/libs-back/COPYING.LIB") -Text "the toolchain's own text"
    New-GpLicenseTestFile -Path (Join-Path $script:package "usr/lib/libgnustep-base.so.1.31") -Text "base"
    New-GpLicenseTestFile -Path (Join-Path $script:package "usr/lib/libgnustep-gui.so.0.32") -Text "someone else's build"
    New-GpLicenseTestFile -Path (Join-Path $script:package "usr/bundle/libgnustep-back-032") -Text "back"
    Mock Get-Command { $null } -ParameterFilter { $Name -eq "dpkg" }

    $result = Copy-GpRuntimeLibraryLicenses -PackageRoot $script:package -LicenseDirectory "licenses" -Platform "linux" -ToolchainRoot $toolchain

    @($result.Entries).Name | Should -Be @("libs-back", "libs-base")
    $result.Entries[1].Version | Should -Be "abc123"
    $result.Entries[1].License | Should -Be "LGPL-2.1-or-later"
    $result.Entries[1].Source | Should -Match "libgnustep-base\.so\.1\.31\. It has no licence texts; these are from the project's commit [0-9a-f]{40}"
    $result.Entries[0].Source | Should -Match "libgnustep-back-032 and these licence texts"
    Get-Content -Raw (Join-Path $script:package "licenses/runtime/libs-back/COPYING.LIB") | Should -Be "the toolchain's own text"
    Get-Content -Raw (Join-Path $script:package "licenses/runtime/libs-base/COPYING.LIB") | Should -Match "GNU LESSER GENERAL PUBLIC LICENSE"
    $result.Missing | Should -Be @("libgnustep-gui.so.0.32")
    $record = $result.Libraries | Where-Object { $_.path -eq "usr/lib/libgnustep-base.so.1.31" }
    $record.origin | Should -Be "toolchain"
    $record.package | Should -Be "libs-base"
    $record.sourcePackage | Should -BeNullOrEmpty
  }

  It "warns about a library without a text, or fails with compliance.requireLicenseTexts" {
    $licenses = [pscustomobject]@{ Missing = @("a.dll"); WithoutText = @() }
    Assert-GpRuntimeLicenseTexts -Manifest @{} -Licenses $licenses 3>$null | Should -Match "^WARNING: .*a\.dll"
    Assert-GpRuntimeLicenseTexts -Manifest @{ compliance = @{ requireLicenseTexts = $false } } -Licenses $licenses 3>$null | Should -Match "^WARNING: "
    $required = @{ compliance = @{ requireLicenseTexts = $true } }
    { Assert-GpRuntimeLicenseTexts -Manifest $required -Licenses $licenses } | Should -Throw "*a.dll*compliance.requireLicenseTexts is true*"
    Assert-GpRuntimeLicenseTexts -Manifest $required -Licenses ([pscustomobject]@{ Missing = @(); WithoutText = @() }) | Should -BeNullOrEmpty
  }

  It "uses compliance.requireLicenseTexts in both backends and the schema" {
    foreach ($backend in @("msi", "appimage")) {
      Get-Content -Raw -LiteralPath (Join-Path $script:repoRoot "backends/$backend/lib/$backend.ps1") | Should -Match 'Assert-GpRuntimeLicenseTexts -Manifest \$Context\.Manifest -Licenses \$runtimeLicenses'
    }
    $schema = Get-Content -Raw -LiteralPath (Join-Path $script:repoRoot "schemas/gnustep-packager.schema.json") | ConvertFrom-Json
    $schema.properties.compliance.properties.requireLicenseTexts.type | Should -Be "boolean"
  }
}
