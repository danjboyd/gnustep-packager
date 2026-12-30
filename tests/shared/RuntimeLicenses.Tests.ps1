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
    # The toolchain's copies are other versions than the installed ones.
    $toolchain = Join-Path $script:root "toolchain"
    New-GpLicenseTestFile -Path (Join-Path $clang "bin/libpng16-16.dll") -Text "installed libpng"
    New-GpLicenseTestFile -Path (Join-Path $clang "share/licenses/libpng/LICENSE") -Text "installed libpng terms"
    New-GpLicenseTestFile -Path (Join-Path $toolchain "clang64/bin/libpng16-16.dll") -Text "toolchain libpng"
    New-GpLicenseTestFile -Path (Join-Path $toolchain "clang64/share/licenses/libpng/LICENSE") -Text "toolchain libpng terms"
    New-GpLicenseTestFile -Path (Join-Path $script:package "runtime/bin/libpng16-16.dll") -Text "toolchain libpng"
    # Neither has these.
    New-GpLicenseTestFile -Path (Join-Path $script:package "runtime/bin/WinUITheme.dll") -Text "a theme"
    New-GpLicenseTestFile -Path (Join-Path $script:package "runtime/bin/libicudt78.dll") -Text "ICU"
    # The same name as an installed DLL, but another build of it.
    New-GpLicenseTestFile -Path (Join-Path $clang "bin/zlib1.dll") -Text "installed zlib1.dll"
    New-GpLicenseTestFile -Path (Join-Path $script:package "runtime/bin/zlib1.dll") -Text "the app's own build"
    New-GpLicenseTestFile -Path (Join-Path $clang "share/licenses/cairo/COPYING") -Text "cairo terms"
    New-GpLicenseTestFile -Path (Join-Path $clang "share/licenses/cairo/extra/COPYING") -Text "cairo extra terms"
    New-GpLicenseTestFile -Path (Join-Path $clang "share/doc/gmp/COPYING.LESSER") -Text "gmp terms"
    New-GpLicenseTestFile -Path (Join-Path $clang "share/licenses/zlib/LICENSE") -Text "zlib terms"

    Mock Get-GpMsys2PacmanPath { Join-Path $script:system "usr/bin/pacman.exe" }
    Mock Invoke-GpPackageQuery {
      if ($ArgumentList[0] -eq "-Ql") {
        return @(
          "clang-cairo /clang64/bin/", "clang-cairo /clang64/bin/libcairo-2.dll",
          "clang-cairo /clang64/share/licenses/cairo/", "clang-cairo /clang64/share/licenses/cairo/COPYING", "clang-cairo /clang64/share/licenses/cairo/extra/COPYING",
          "clang-gmp /clang64/bin/libgmp-10.dll", "clang-gmp /clang64/share/doc/gmp/COPYING.LESSER", "clang-gmp /clang64/share/doc/gmp/manual.txt",
          "clang-silent /clang64/bin/libsilent-1.dll",
          "clang-libpng /clang64/bin/libpng16-16.dll", "clang-libpng /clang64/share/licenses/libpng/LICENSE",
          "clang-zlib /clang64/bin/zlib1.dll", "clang-zlib /clang64/share/licenses/zlib/LICENSE",
          "clang-unused /clang64/bin/libunused.dll", "clang-unused /clang64/share/licenses/unused/COPYING"
        )
      }
      return @(
        "Name            : clang-cairo", "Version         : 1.18.4-4", "URL             : https://cairographics.org/", "Licenses        : spdx:LGPL-2.1-or-later OR MPL-1.1", "Depends On      : a  b",
        "Name            : clang-gmp", "Version         : 6.3.0-2", "Licenses        : LGPL3  GPL",
        "Name            : clang-libpng", "Version         : 1.6.59-2",
        "Name            : clang-zlib", "Version         : 1.4-4"
      )
    }

    $result = Copy-GpRuntimeLibraryLicenses -PackageRoot $script:package -LicenseDirectory "metadata/licenses" -Platform "windows" -ToolchainRoot $toolchain -DeclaredEntries @([pscustomobject]@{ Name = "WinUITheme theme"; StageRelativePath = "metadata/licenses/WinUITheme.txt" })

    @($result.Entries).Name | Should -Be @("clang-cairo", "clang-gmp", "clang-libpng", "clang-zlib")
    $result.Entries[0].Version | Should -Be "1.18.4-4"
    $result.Entries[0].License | Should -Be "LGPL-2.1-or-later OR MPL-1.1"
    $result.Entries[0].Homepage | Should -Be "https://cairographics.org/"
    $result.Entries[0].StageRelativePath | Should -Be "metadata/licenses/runtime/clang-cairo"
    $result.Entries[1].License | Should -Be "LGPL3, GPL"
    $licences = Join-Path $script:package "metadata/licenses/runtime"
    Get-Content -Raw (Join-Path $licences "clang-cairo/COPYING") | Should -Be "cairo terms"
    Get-Content -Raw (Join-Path $licences "clang-cairo/extra/COPYING") | Should -Be "cairo extra terms"
    Get-Content -Raw (Join-Path $licences "clang-gmp/COPYING.LESSER") | Should -Be "gmp terms"
    # The toolchain's own text goes with its copy, and no version is claimed.
    Get-Content -Raw (Join-Path $licences "clang-libpng/LICENSE") | Should -Be "toolchain libpng terms"
    $result.Entries[2].Version | Should -BeNullOrEmpty
    Get-Content -Raw (Join-Path $licences "clang-zlib/LICENSE") | Should -Be "zlib terms"
    $result.Entries[3].Version | Should -BeNullOrEmpty
    $result.Entries[3].Source | Should -Match "zlib1.dll.*installed version 1.4-4, which may differ"
    @(Get-ChildItem -LiteralPath $licences).Name | Sort-Object | Should -Be @("clang-cairo", "clang-gmp", "clang-libpng", "clang-zlib")
    $result.Missing | Should -Be @("libicudt78.dll")
    $result.WithoutText | Should -Be @("libsilent-1.dll")
    Get-GpMissingLicenseWarning -Missing $result.Missing -WithoutText $result.WithoutText |
      Should -Match "2 runtime libraries.*installed package: libicudt78\.dll\. .*no licence file: libsilent-1\.dll\."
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
      return @("libcairo2:amd64|1.18.0-3|https://cairographics.org/")
    }

    $result = Copy-GpRuntimeLibraryLicenses -PackageRoot $script:package -LicenseDirectory "metadata/licenses" -Platform "linux" -DocumentationRoot $docs -CommonLicenseRoot $common

    @($result.Entries).Name | Should -Be @("libcairo2")
    $result.Entries[0].Version | Should -Be "1.18.0-3"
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
      return @("gnustep-clang-libs-gui|0.32.0-1|")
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

  It "lists every library when there is no package manager to ask" {
    New-GpLicenseTestFile -Path (Join-Path $script:package "runtime/bin/a.dll") -Text "a"
    Mock Get-GpMsys2PacmanPath { $null }
    $result = Copy-GpRuntimeLibraryLicenses -PackageRoot $script:package -LicenseDirectory "licenses" -Platform "windows"
    @($result.Entries).Count | Should -Be 0
    $result.Missing | Should -Be @("a.dll")
    Get-GpMissingLicenseWarning -Missing $result.Missing | Should -Match "1 runtime library .*installed package: a\.dll\."
  }

  It "says nothing for a package without libraries" {
    New-GpLicenseTestFile -Path (Join-Path $script:package "app/readme.txt") -Text "a"
    $result = Copy-GpRuntimeLibraryLicenses -PackageRoot $script:package -LicenseDirectory "licenses" -Platform "windows"
    @($result.Entries).Count | Should -Be 0
    Get-GpMissingLicenseWarning -Missing $result.Missing | Should -BeNullOrEmpty
  }
}
