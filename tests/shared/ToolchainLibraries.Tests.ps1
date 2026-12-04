Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# The GNUstep libraries in a payload must be the toolchain's (MSYS2's GNUstep
# 1.32/0.33 update renamed every DLL, so a stale 1_31 copy can sit beside the
# new one), and provenance records which MSYS2 package build a root carries.
Describe "GNUstep toolchain libraries and MSYS2 package provenance" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\.."))
    . (Join-Path $script:repoRoot "scripts/lib/core.ps1")
    . (Join-Path $script:repoRoot "backends/msi/lib/msi.ps1")

    function Write-GpTestFile([string]$Path, [string]$Content) {
      New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
      [System.IO.File]::WriteAllText($Path, $Content)
    }

    function New-GpPacmanEntry([string]$Root, [string]$Name, [string]$Version) {
      $full = "mingw-w64-clang-x86_64-$Name"
      Write-GpTestFile (Join-Path $Root "var/lib/pacman/local/$full-$Version/desc") ("%NAME%`n$full`n`n%VERSION%`n$Version`n`n%BASE%`n$full`n`n")
    }

    # A Windows root after the update, and an install tree staged from it.
    function New-GpLibraryCase {
      $case = Join-Path $script:tempRoot ("case-" + [guid]::NewGuid().ToString("N"))
      $root = Join-Path $case "toolchain"
      Write-GpTestFile (Join-Path $root "clang64/bin/gnustep-base-1_32.dll") "base 1.32.0"
      Write-GpTestFile (Join-Path $root "clang64/bin/gnustep-gui-0_33.dll") "gui 0.33.0"
      Write-GpTestFile (Join-Path $root "clang64/bin/libobjc-4.dll") "objc 2.3"
      Write-GpTestFile (Join-Path $root "clang64/lib/GNUstep/Bundles/libgnustep-back-033.bundle/libgnustep-back-033.dll") "back 0.33.0"
      $install = Join-Path $case "install"
      foreach ($relative in @("clang64/bin/gnustep-base-1_32.dll", "clang64/bin/gnustep-gui-0_33.dll", "clang64/bin/libobjc-4.dll")) {
        Write-GpTestFile (Join-Path $install ("runtime/bin/" + (Split-Path -Leaf $relative))) ([System.IO.File]::ReadAllText((Join-Path $root $relative)))
      }
      Write-GpTestFile (Join-Path $install "runtime/lib/GNUstep/Bundles/libgnustep-back-033.bundle/libgnustep-back-033.dll") "back 0.33.0"
      Write-GpTestFile (Join-Path $install "runtime/bin/libcairo-2.dll") "not GNUstep"
      return [pscustomobject]@{ Root = $root; Install = $install; Log = (Join-Path $case "package.log") }
    }
  }

  BeforeEach {
    $script:tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-toolchain-libs-" + [guid]::NewGuid().ToString("N"))
  }

  AfterEach {
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:tempRoot
  }

  It "finds nothing when every GNUstep library is the toolchain's" {
    $case = New-GpLibraryCase
    @(Get-GpPayloadForeignToolchainLibraries -ToolchainRoot $case.Root -PayloadRoot $case.Install).Count | Should -Be 0
  }

  It "names a stale library from the old version and a copy that differs" {
    $case = New-GpLibraryCase
    Write-GpTestFile (Join-Path $case.Install "runtime/bin/gnustep-base-1_31.dll") "base 1.31.1"
    Write-GpTestFile (Join-Path $case.Install "runtime/bin/gnustep-gui-0_33.dll") "gui 0.33.0 from somewhere else"

    $found = @(Get-GpPayloadForeignToolchainLibraries -ToolchainRoot $case.Root -PayloadRoot $case.Install)

    $found.Count | Should -Be 2
    $stale = $found | Where-Object { $_.RelativePath -eq "runtime/bin/gnustep-base-1_31.dll" }
    $stale.Reason | Should -Be "not-in-toolchain"
    $differs = $found | Where-Object { $_.RelativePath -eq "runtime/bin/gnustep-gui-0_33.dll" }
    $differs.Reason | Should -Be "differs"
    $differs.ToolchainSha256 | Should -Be ((Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $case.Root "clang64/bin/gnustep-gui-0_33.dll")).Hash.ToLowerInvariant())
  }

  It "warns by default and fails with backends.msi.validation.requireToolchainLibraries" {
    $case = New-GpLibraryCase
    Write-GpTestFile (Join-Path $case.Install "runtime/bin/gnustep-base-1_31.dll") "base 1.31.1"

    $lines = @(Assert-GpMsiToolchainLibraries -Config ([pscustomobject]@{ RequireToolchainLibraries = $false }) -InstallRoot $case.Install -ToolchainRoot $case.Root -LogPath $case.Log -WarningAction SilentlyContinue)
    $lines.Count | Should -Be 1
    $lines[0] | Should -BeLike "runtime/bin/gnustep-base-1_31.dll is not in the toolchain*"
    Get-Content -Raw $case.Log | Should -BeLike "*1 issue(s); warning only (set backends.msi.validation.requireToolchainLibraries to fail)*"

    { Assert-GpMsiToolchainLibraries -Config ([pscustomobject]@{ RequireToolchainLibraries = $true }) -InstallRoot $case.Install -ToolchainRoot $case.Root -LogPath $case.Log } |
      Should -Throw "*1 librar(ies) in the install tree are not the toolchain's*gnustep-base-1_31.dll*"
  }

  It "does nothing without a toolchain root" {
    $case = New-GpLibraryCase
    Write-GpTestFile (Join-Path $case.Install "runtime/bin/gnustep-base-1_31.dll") "base 1.31.1"
    @(Assert-GpMsiToolchainLibraries -Config ([pscustomobject]@{ RequireToolchainLibraries = $true }) -InstallRoot $case.Install -ToolchainRoot "" -LogPath $case.Log).Count | Should -Be 0
  }

  It "is wired into MSI packaging and the schema" {
    $source = Get-Content -Raw -LiteralPath (Join-Path $script:repoRoot "backends/msi/lib/msi.ps1")
    $source | Should -Match 'Assert-GpMsiToolchainLibraries -Config \$Config -InstallRoot \$WorkPaths\.InstallRoot -ToolchainRoot \$env:GP_GNUSTEP_CLI_ROOT'
    $schema = Get-Content -Raw -LiteralPath (Join-Path $script:repoRoot "schemas/gnustep-packager.schema.json") | ConvertFrom-Json
    $schema.properties.backends.properties.msi.properties.validation.properties.requireToolchainLibraries.type | Should -Be "boolean"
  }

  It "reads the MSYS2 GNUstep packages from a root's pacman database" {
    $root = Join-Path $script:tempRoot "windows"
    New-GpPacmanEntry $root "gnustep-base" "1.32.0-1"
    New-GpPacmanEntry $root "gnustep-gui" "0.33.0-1"
    New-GpPacmanEntry $root "libobjc2" "2.3-1"
    New-GpPacmanEntry $root "cairo" "1.18.4-1"

    $packages = @(Get-GpToolchainMsys2Packages -Root $root)

    @($packages | ForEach-Object { "{0} {1}" -f $_["name"], $_["version"] }) | Should -Be @("gnustep-base 1.32.0-1", "gnustep-gui 0.33.0-1", "libobjc2 2.3-1")
    @(Get-GpToolchainMsys2Packages -Root (Join-Path $script:tempRoot "no-database")).Count | Should -Be 0
  }

  It "shows the package build in the toolchain line, and ignores a TBD inventory revision" {
    $root = Join-Path $script:tempRoot "windows"
    Write-GpTestFile (Join-Path $root "clang64/include/GNUstepBase/GSConfig.h") "#define GNUSTEP_BASE_VERSION 1.31.1`n"
    Write-GpTestFile (Join-Path $root "component-inventory.json") '{ "components": [ { "name": "libs-base", "version": "TBD", "source_revision": "TBD" } ] }'
    New-GpPacmanEntry $root "gnustep-base" "1.31.1-10.5"

    $versions = Get-GpGnustepToolchainVersions -Root $root

    $versions.builtFrom | Should -Be "packages"
    @($versions.packages)[0]["version"] | Should -Be "1.31.1-10.5"
    Format-GpGnustepToolchainVersions -Versions $versions | Should -BeLike "gnustep-base 1.31.1, *(MSYS2 package gnustep-base 1.31.1-10.5)"
  }
}
