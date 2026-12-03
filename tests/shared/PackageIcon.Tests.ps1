Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# The app icon beside each artifact (<artifact-base>.icon.png) and in the update
# feed (package.icon), for catalogs and download pages such as App Library.
Describe "App icon sidecar and feed fields" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\.."))
    $script:baseManifestPath = Join-Path $script:repoRoot "examples/sample-linux/package.manifest.json"
    . (Join-Path $script:repoRoot "scripts/lib/core.ps1")

    function New-GpTestPng([string]$Path, [int]$Width, [int]$Height) {
      # Signature plus an IHDR header: all the icon code reads.
      $bytes = [System.Collections.Generic.List[byte]]::new()
      $bytes.AddRange([byte[]](0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13))
      $bytes.AddRange([System.Text.Encoding]::ASCII.GetBytes("IHDR"))
      foreach ($value in @($Width, $Height)) {
        foreach ($shift in @(24, 16, 8, 0)) { $bytes.Add([byte](($value -shr $shift) -band 0xFF)) }
      }
      $bytes.AddRange([byte[]](8, 6, 0, 0, 0, 0, 0, 0, 0))
      New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
      [System.IO.File]::WriteAllBytes($Path, $bytes.ToArray())
    }

    function New-GpIconContext {
      param(
        [Parameter(Mandatory = $true)][string]$TempRoot,
        [scriptblock]$Customize
      )

      $manifest = Get-GpJsonFile -Path $script:baseManifestPath
      $manifest["payload"]["stageRoot"] = (Join-Path $TempRoot "stage")
      $manifest["updates"] = [ordered]@{
        enabled = $true
        publicEDKey = "zhJy7ojERZsU55cvzuifdKiIIR2u3KeSp5M8GRFJrhM="
        provider = "github-release-feed"
        channel = "stable"
        github = @{ owner = "example-org"; repo = "sample-app"; tagPattern = "v{version}" }
      }
      $manifest["backends"]["appimage"]["updates"] = @{ feedUrl = "https://example.invalid/updates/linux/stable.json" }
      if ($Customize) { & $Customize $manifest }
      $manifestPath = Join-Path (Split-Path -Parent $script:baseManifestPath) ("pester-icon-" + [guid]::NewGuid().ToString("N") + ".json")
      $manifest | ConvertTo-Json -Depth 20 | Set-Content -Path $manifestPath -Encoding utf8
      try {
        return Get-GpManifestContext -Path $manifestPath
      } finally {
        Remove-Item -Force -ErrorAction SilentlyContinue $manifestPath
      }
    }

    function Get-GpTestFeed($Context, [string]$ArtifactPath) {
      $icon = Write-GpPackageIconSidecar -Context $Context -ArtifactPath $ArtifactPath
      $feedPath = Write-GpUpdateFeedDocument -Context $Context -Backend "appimage" -ArtifactPath $ArtifactPath -Icon $icon -Assets @(
        [ordered]@{ backend = "appimage"; kind = "appimage"; name = (Split-Path -Leaf $ArtifactPath); sha256 = "x"; sizeBytes = 1 }
      )
      return [pscustomobject]@{ Icon = $icon; Feed = (Get-GpJsonFile -Path $feedPath) }
    }
  }

  BeforeEach {
    $script:tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-icon-" + [guid]::NewGuid().ToString("N"))
    $script:artifactPath = Join-Path $script:tempRoot "dist/SampleGNUstepLinuxApp-0.1.0-x86_64.AppImage"
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $script:artifactPath) | Out-Null
    Set-Content -Path $script:artifactPath -Value "placeholder"
  }

  AfterEach {
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:tempRoot
  }

  It "copies the AppImage icon beside the artifact and links it from the feed, with the summary" {
    New-GpTestPng -Path (Join-Path $script:tempRoot "stage/metadata/icons/sample-linux.png") -Width 512 -Height 512
    $context = New-GpIconContext -TempRoot $script:tempRoot
    $result = Get-GpTestFeed $context $script:artifactPath

    $iconPath = Join-Path (Split-Path -Parent $script:artifactPath) "SampleGNUstepLinuxApp-0.1.0-x86_64.icon.png"
    Test-Path -LiteralPath $iconPath | Should -BeTrue
    $result.Icon.SourceField | Should -Be "backends.appimage.iconRelativePath"
    $result.Icon.Warning | Should -BeNullOrEmpty

    $package = $result.Feed["package"]
    $package["summary"] | Should -Be "Reference manifest for Linux AppImage packaging validation."
    $package["icon"]["name"] | Should -Be "SampleGNUstepLinuxApp-0.1.0-x86_64.icon.png"
    $package["icon"]["url"] | Should -Be "https://github.com/example-org/sample-app/releases/download/v0.1.0/SampleGNUstepLinuxApp-0.1.0-x86_64.icon.png"
    $package["icon"]["sha256"] | Should -Be ((Get-FileHash -Algorithm SHA256 -LiteralPath $iconPath).Hash.ToLowerInvariant())
    $package["icon"]["width"] | Should -Be 512
    $package["icon"]["height"] | Should -Be 512
  }

  It "prefers package.icon, and warns about an icon under 256 px" {
    New-GpTestPng -Path (Join-Path $script:tempRoot "stage/metadata/icons/sample-linux.png") -Width 512 -Height 512
    New-GpTestPng -Path (Join-Path $script:tempRoot "stage/metadata/icons/catalog.png") -Width 128 -Height 128
    $context = New-GpIconContext -TempRoot $script:tempRoot -Customize { param($m) $m["package"]["icon"] = "metadata/icons/catalog.png" }
    $icon = Write-GpPackageIconSidecar -Context $context -ArtifactPath $script:artifactPath -WarningAction SilentlyContinue
    $icon.SourceField | Should -Be "package.icon"
    $icon.Width | Should -Be 128
    $icon.Warning | Should -BeLike "*128x128*256x256*"
  }

  It "refuses a package.icon that is missing or not a PNG" {
    $context = New-GpIconContext -TempRoot $script:tempRoot -Customize { param($m) $m["package"]["icon"] = "metadata/icons/missing.png" }
    { Write-GpPackageIconSidecar -Context $context -ArtifactPath $script:artifactPath } | Should -Throw "*package.icon was not found*"
    $context = New-GpIconContext -TempRoot $script:tempRoot -Customize { param($m) $m["package"]["icon"] = "metadata/icons/app.ico" }
    { Write-GpPackageIconSidecar -Context $context -ArtifactPath $script:artifactPath } | Should -Throw "*must name a staged .png*"
    Set-Content -Path (Join-Path (New-Item -ItemType Directory -Force -Path (Join-Path $script:tempRoot "stage/metadata/icons")) "fake.png") -Value "not a png"
    $context = New-GpIconContext -TempRoot $script:tempRoot -Customize { param($m) $m["package"]["icon"] = "metadata/icons/fake.png" }
    { Write-GpPackageIconSidecar -Context $context -ArtifactPath $script:artifactPath } | Should -Throw "*is not a PNG*"
  }

  It "skips an MSI .ico, and writes no icon and no feed fields when there's no PNG" {
    $context = New-GpIconContext -TempRoot $script:tempRoot -Customize {
      param($m)
      $m["backends"]["appimage"]["iconRelativePath"] = "metadata/icons/absent.png"
      $m["backends"]["msi"] = @{ enabled = $false; iconRelativePath = "metadata/icons/app.ico" }
      $m["package"].Remove("summary")
    }
    $result = Get-GpTestFeed $context $script:artifactPath
    $result.Icon | Should -BeNullOrEmpty
    $result.Feed["package"].Contains("icon") | Should -BeFalse
    $result.Feed["package"].Contains("summary") | Should -BeFalse
  }

  It "accepts package.icon in the schema" {
    $schema = Get-Content -Raw -LiteralPath (Join-Path $script:repoRoot "schemas/gnustep-packager.schema.json") | ConvertFrom-Json
    $schema.properties.package.properties.icon.type | Should -Be "string"
  }

  It "is wired into both backends" {
    foreach ($relative in @("backends/msi/lib/msi.ps1", "backends/appimage/lib/appimage.ps1")) {
      $source = Get-Content -Raw -LiteralPath (Join-Path $script:repoRoot $relative)
      $source | Should -Match 'Write-GpPackageIconSidecar -Context \$Context -ArtifactPath \$artifacts\.ArtifactPath'
      $source | Should -Match 'Write-GpUpdateFeedDocument [^\r\n]*-Icon \$iconSidecar'
    }
  }
}
