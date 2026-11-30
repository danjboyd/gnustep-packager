Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Roots shaped like a gnustep-cli-new v0.1.9 Windows install. The carry-layer.json
# here is trimmed from the published gnustep-carry-windows-amd64-msys2-clang64-0.1.9.zip
# (read 2026-11-18): the same 4 carried files, and 2 of its 18 patch ids.
Describe "Toolchain variant" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\\.."))
    . (Join-Path $script:repoRoot "scripts\\lib\\core.ps1")
    $script:workRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-toolchain-variant-" + [guid]::NewGuid().ToString("N"))
    $script:base = "https://github.com/danjboyd/gnustep-cli-new/releases/download"

    function New-GpVariantRoot([string]$Name, [string]$State, [switch]$Layer) {
      $root = Join-Path $script:workRoot $Name
      New-Item -ItemType Directory -Force -Path (Join-Path $root "state") | Out-Null
      if ($State) { Set-Content -Path (Join-Path $root "state/cli-state.json") -Value $State }
      if ($Layer) {
        Set-Content -Path (Join-Path $root "carry-layer.json") -Value @'
{
  "schema_version": 1,
  "target": "windows-amd64-msys2-clang64",
  "release": "0.1.9",
  "requires_toolchain_sha256": "017facad5500cd7490fc58ac97a7961d0e240cd4a49f811977923d671c06d43a",
  "patches": [
    {"id": "win32-per-monitor-dpi", "library": "libs-back"},
    {"id": "gui-theme-live-switch", "library": "libs-gui"}
  ],
  "files": [
    {"path": "clang64/bin/gnustep-base-1_31.dll"},
    {"path": "clang64/bin/gnustep-gui-0.dll"},
    {"path": "clang64/bin/gpbs.exe"},
    {"path": "clang64/lib/GNUstep/Bundles/libgnustep-back-032.bundle/libgnustep-back-032.dll"}
  ]
}
'@
      }
      return $root
    }
  }

  AfterAll {
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:workRoot
  }

  It "reads a patched root's variant, patches and carried files" {
    $root = New-GpVariantRoot -Name "patched" -Layer -State '{"toolchain_variant": "patched", "carry_layer": {"release": "0.1.9", "sha256": "7bd23d54", "patches": ["win32-per-monitor-dpi", "gui-theme-live-switch"]}}'
    $info = Get-GpToolchainVariant -Root $root
    $info.variant | Should -Be "patched"
    $info.carryLayerRelease | Should -Be "0.1.9"
    $info.patches | Should -Be @("win32-per-monitor-dpi", "gui-theme-live-switch")
    $info.carriedFiles.Count | Should -Be 4
    $info.carriedFiles | Should -Contain "clang64/bin/gnustep-gui-0.dll"
  }

  It "treats a state file without toolchain_variant (before v0.1.9) as stock, and a missing one as unknown" {
    $old = New-GpVariantRoot -Name "pre-019" -State '{"installed_version": "0.1.8"}'
    $info = Get-GpToolchainVariant -Root $old
    $info.variant | Should -Be "stock"
    @($info.patches).Count | Should -Be 0
    $info.carriedFiles.Count | Should -Be 0
    Get-GpToolchainVariant -Root (New-GpVariantRoot -Name "no-state") | Should -BeNullOrEmpty
  }

  It "accepts stock anywhere and patched on MSI with a v0.1.9 manifest" {
    Get-GpToolchainVariantProblem -Variant "stock" -Backend "appimage" -ManifestUrl "$script:base/v0.1.8/release-manifest.json" | Should -BeNullOrEmpty
    Get-GpToolchainVariantProblem -Variant "" -Backend "dmg" -ManifestUrl "" | Should -BeNullOrEmpty
    Get-GpToolchainVariantProblem -Variant "patched" -Backend "msi" -ManifestUrl "$script:base/v0.1.9/release-manifest.json" | Should -BeNullOrEmpty
    Get-GpToolchainVariantProblem -Variant "patched" -Backend "msi" -ManifestUrl "$script:base/v0.1.10/release-manifest.json" | Should -BeNullOrEmpty
    # A mirror or -dev manifest isn't judged here; setup reports it.
    Get-GpToolchainVariantProblem -Variant "patched" -Backend "msi" -ManifestUrl "https://mirror.example/release-manifest.json" | Should -BeNullOrEmpty
  }

  It "accepts patched on AppImage from v0.1.10, the first release with a Linux layer" {
    Get-GpToolchainVariantProblem -Variant "patched" -Backend "appimage" -ManifestUrl "$script:base/v0.1.10/release-manifest.json" | Should -BeNullOrEmpty
    Get-GpToolchainVariantProblem -Variant "patched" -Backend "appimage" -ManifestUrl "$script:base/v0.1.11/release-manifest.json" | Should -BeNullOrEmpty
    Get-GpToolchainVariantProblem -Variant "patched" -Backend "appimage" -ManifestUrl "https://mirror.example/release-manifest.json" | Should -BeNullOrEmpty
  }

  It "refuses an unknown value, patched on DMG, and patched with a manifest older than the backend's first layer" {
    Get-GpToolchainVariantProblem -Variant "Patched-ish" -Backend "msi" -ManifestUrl "" | Should -BeLike "*must be 'stock' or 'patched'*"
    Get-GpToolchainVariantProblem -Variant "patched" -Backend "dmg" -ManifestUrl "" | Should -BeLike "*needs the MSI or AppImage backend*dmg*"
    Get-GpToolchainVariantProblem -Variant "patched" -Backend "msi" -ManifestUrl "$script:base/v0.1.8/release-manifest.json" | Should -BeLike "*msi backend needs gnustep-cli-new v0.1.9 or later*v0.1.8*"
    Get-GpToolchainVariantProblem -Variant "patched" -Backend "appimage" -ManifestUrl "$script:base/v0.1.9/release-manifest.json" | Should -BeLike "*appimage backend needs gnustep-cli-new v0.1.10 or later*v0.1.9*"
  }

  Context "the Linux layer (v0.1.10 and later)" {
    BeforeAll {
      . (Join-Path $script:repoRoot "backends/appimage/lib/appimage.ps1")
      # Shaped like gnustep-carry-linux-ubuntu2404-amd64-clang-0.1.11.zip's
      # carry-layer.json (read 2026-11-30): three real copies of the gui
      # library and the back bundle, each with sha256 and stock_sha256. The
      # digests here are of the stand-in contents written below.
      $script:stockGui = [System.Text.Encoding]::UTF8.GetBytes("stock gui")
      $script:patchedGui = [System.Text.Encoding]::UTF8.GetBytes("patched gui")
      function Get-GpTestSha([byte[]]$Bytes) {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { return ([System.BitConverter]::ToString($sha.ComputeHash($Bytes)) -replace "-", "").ToLowerInvariant() } finally { $sha.Dispose() }
      }
      $stockSha = Get-GpTestSha $script:stockGui
      $patchedSha = Get-GpTestSha $script:patchedGui
      $files = @(
        foreach ($name in @("libgnustep-gui.so", "libgnustep-gui.so.0.32", "libgnustep-gui.so.0.32.0")) {
          [ordered]@{ path = "Local/Library/Libraries/$name"; stock_sha256 = $stockSha; sha256 = $patchedSha }
        }
      )
      $files += [ordered]@{ path = "Local/Library/Bundles/libgnustep-back-032.bundle/libgnustep-back-032"; stock_sha256 = "ca5f8da0"; sha256 = "4cee39c3" }
      $script:linuxRoot = Join-Path $script:workRoot "linux-patched"
      New-Item -ItemType Directory -Force -Path (Join-Path $script:linuxRoot "state") | Out-Null
      Set-Content -Path (Join-Path $script:linuxRoot "state/cli-state.json") -Value '{"toolchain_variant": "patched", "carry_layer": {"release": "0.1.11", "sha256": "1f2e", "patches": ["gui-command-key-bindings-linux", "gui-theme-live-switch-linux"]}}'
      ([ordered]@{ schema_version = 1; target = "linux-ubuntu2404-amd64-clang"; release = "0.1.11"; files = $files } | ConvertTo-Json -Depth 5) |
        Set-Content -Path (Join-Path $script:linuxRoot "carry-layer.json")

      function New-GpTestAppDir([string]$Name, [byte[]]$SoBytes, [byte[]]$FullBytes) {
        $root = Join-Path $script:workRoot $Name
        $lib = Join-Path $root "usr/runtime/lib"
        New-Item -ItemType Directory -Force -Path $lib | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $lib "libgnustep-gui.so.0.32.0"), $FullBytes)
        [System.IO.File]::WriteAllBytes((Join-Path $lib "libgnustep-gui.so.0.32"), $SoBytes)
        [System.IO.File]::WriteAllBytes((Join-Path $lib "unrelated.so"), $script:stockGui)
        return $root
      }
    }

    It "reads each carried file's patched and stock digests" {
      $info = Get-GpToolchainVariant -Root $script:linuxRoot
      $info.variant | Should -Be "patched"
      @($info.carriedFileHashes).Count | Should -Be 4
      $gui = @($info.carriedFileHashes | Where-Object { $_.Path -eq "Local/Library/Libraries/libgnustep-gui.so.0.32.0" })[0]
      $gui.StockSha256 | Should -Be (Get-GpTestSha $script:stockGui)
      $gui.Sha256 | Should -Be (Get-GpTestSha $script:patchedGui)
    }

    It "finds a stock copy of a carried file in the payload, by name and digest" {
      $appDir = New-GpTestAppDir -Name "appdir-mixed" -SoBytes $script:stockGui -FullBytes $script:patchedGui
      $info = Get-GpToolchainVariant -Root $script:linuxRoot
      $stock = @(Get-GpPayloadStockCarriedFiles -VariantInfo $info -PayloadRoot $appDir)
      $stock.Count | Should -Be 1
      $stock[0].RelativePath | Should -Be "usr/runtime/lib/libgnustep-gui.so.0.32"
      $stock[0].CarriedPath | Should -Be "Local/Library/Libraries/libgnustep-gui.so.0.32"
    }

    It "fails AppImage validation on a stock copy, and passes when every copy is patched" {
      $mixed = New-GpTestAppDir -Name "appdir-stock" -SoBytes $script:stockGui -FullBytes $script:patchedGui
      { Assert-GpAppImageCarriedFilesPatched -ExpandedRoot $mixed -ToolchainRoot $script:linuxRoot } |
        Should -Throw "*patched variant (carry layer 0.1.11)*usr/runtime/lib/libgnustep-gui.so.0.32 is the stock build of Local/Library/Libraries/libgnustep-gui.so.0.32*"
      $good = New-GpTestAppDir -Name "appdir-patched" -SoBytes $script:patchedGui -FullBytes $script:patchedGui
      $log = Join-Path $script:workRoot "validate.log"
      @(Assert-GpAppImageCarriedFilesPatched -ExpandedRoot $good -ToolchainRoot $script:linuxRoot -LogPath $log).Count | Should -Be 0
      Get-Content -Raw -LiteralPath $log | Should -Match "no stock copy of a carried file"
    }

    It "skips the check on a stock toolchain or with no toolchain root" {
      $mixed = New-GpTestAppDir -Name "appdir-stock-host" -SoBytes $script:stockGui -FullBytes $script:stockGui
      $stockRoot = New-GpVariantRoot -Name "linux-stock" -State '{"toolchain_variant": "stock", "carry_layer": null}'
      @(Assert-GpAppImageCarriedFilesPatched -ExpandedRoot $mixed -ToolchainRoot $stockRoot).Count | Should -Be 0
      @(Assert-GpAppImageCarriedFilesPatched -ExpandedRoot $mixed -ToolchainRoot "").Count | Should -Be 0
    }

    It "ignores a v0.1.9-style layer that records no stock digests" {
      $info = Get-GpToolchainVariant -Root (New-GpVariantRoot -Name "patched-019" -Layer -State '{"toolchain_variant": "patched"}')
      $appDir = New-GpTestAppDir -Name "appdir-019" -SoBytes $script:stockGui -FullBytes $script:stockGui
      @(Get-GpPayloadStockCarriedFiles -VariantInfo $info -PayloadRoot $appDir).Count | Should -Be 0
    }

    It "reports the after-setup check for a patched root, and fails a stock one" {
      Invoke-GpPatchedToolchainCheck -Root $script:linuxRoot 6>$null | Should -Be 0
      Invoke-GpPatchedToolchainCheck -Root (New-GpVariantRoot -Name "linux-stock-check" -State '{"toolchain_variant": "stock"}') 6>$null | Should -Be 1
      Invoke-GpPatchedToolchainCheck -Root "" 6>$null | Should -Be 1
    }
  }

  It "adds the patched variant to the versions line, and leaves stock lines alone" {
    $versions = [ordered]@{ base = "1.31.1"; gui = "0.32.0"; make = "2.9.3"; objc = "2.2.0"; sources = @(); variant = "patched"; patches = [string[]]@("a", "b") }
    Format-GpGnustepToolchainVersions -Versions $versions | Should -Be "gnustep-base 1.31.1, gnustep-gui 0.32.0, gnustep-make 2.9.3, libobjc2 2.2.0 (packaged release headers); patched variant: 2 carried patch(es)"
    $versions.variant = "stock"
    Format-GpGnustepToolchainVersions -Versions $versions | Should -Be "gnustep-base 1.31.1, gnustep-gui 0.32.0, gnustep-make 2.9.3, libobjc2 2.2.0 (packaged release headers)"
  }

  It "wires the input through the reusable workflow" {
    $workflow = Get-Content -Raw -LiteralPath (Join-Path $script:repoRoot ".github/workflows/package-gnustep-app.yml")
    $workflow | Should -Match '(?m)^\s+toolchain-variant:\r?$'
    $workflow | Should -Match 'Get-GpToolchainVariantProblem -Variant ''\$\{\{ inputs\.toolchain-variant \}\}'''
    $workflow | Should -Match '@\("--variant", "patched"\)'
    $workflow | Should -Match '(?m)^\s+- name: Check Toolchain Variant\r?$'
    $workflow | Should -Match '(?m)^\s+- name: Check Toolchain Variant \(Linux\)\r?$'
    $workflow | Should -Match 'GP_TOOLCHAIN_VARIANT: \$\{\{ inputs\.toolchain-variant \}\}'
    $workflow | Should -Match '-ProtectedPaths \$protectedPaths'
    $validate = Get-Content -Raw -LiteralPath (Join-Path $script:repoRoot ".github/workflows/validate-repo.yml")
    $validate | Should -Match '(?ms)linux-patched-variant-reusable-workflow:.*?backend: appimage.*?toolchain-variant: patched.*?/v0\.1\.11/release-manifest\.json'
    $smoke = Get-Content -Raw -LiteralPath (Join-Path $script:repoRoot "scripts/ci/gnustep-cli-new-bootstrap-smoke.sh")
    $smoke | Should -Match 'variant_args="--variant patched"'
  }
}
