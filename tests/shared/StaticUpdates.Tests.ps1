Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Describe "Self-hosted updates (static-https-feed)" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\\.."))
    . (Join-Path $script:repoRoot "scripts\\lib\\core.ps1")
    $script:manifestPath = Join-Path $script:repoRoot "examples/sample-linux/package.manifest.json"
    $script:publishScript = Join-Path $script:repoRoot "scripts/publish-static-updates.ps1"
    $script:feedUrl = "https://updates.example.invalid/app/linux/stable.json"

    # A resolved context for the sample app with these updates settings.
    function New-GpUpdatesContext {
      param([hashtable]$Updates, [hashtable]$AppImageUpdates = @{})

      $context = Get-GpManifestContext -Path $script:manifestPath
      $all = @{
        enabled = $true
        publicEDKey = "zhJy7ojERZsU55cvzuifdKiIIR2u3KeSp5M8GRFJrhM="
        channel = "stable"
        feedUrl = $script:feedUrl
      }
      foreach ($key in $Updates.Keys) { $all[$key] = $Updates[$key] }
      $context.Manifest["updates"] = $all
      $context.Manifest["backends"]["appimage"]["updates"] = $AppImageUpdates
      return $context
    }

    function New-GpStaticContext {
      param([string]$AssetBaseUrl = "https://updates.example.invalid/app/files/{version}", [string]$Notes = "")
      return (New-GpUpdatesContext -Updates @{
        provider = "static-https-feed"
        static = @{ assetBaseUrl = $AssetBaseUrl; releaseNotesUrlPattern = $Notes }
        # What defaults.json fills in for every manifest.
        github = @{ owner = ""; repo = ""; tagPattern = "v{version}"; releaseNotesUrlPattern = "https://github.com/{owner}/{repo}/releases/tag/{tag}" }
      })
    }
  }

  Context "manifest" {
    It "accepts the provider without GitHub settings" {
      $context = New-GpStaticContext
      @(Test-GpManifest -Manifest $context.Manifest) | Should -BeNullOrEmpty
      $context.Manifest["updates"].Remove("github")
      @(Test-GpManifest -Manifest $context.Manifest) | Should -BeNullOrEmpty
    }

    It "is in the schema" {
      $manifest = Get-GpJsonFile -Path $script:manifestPath
      $manifest["updates"] = @{
        enabled = $true; provider = "static-https-feed"; publicEDKey = "zhJy7ojERZsU55cvzuifdKiIIR2u3KeSp5M8GRFJrhM="
        feedUrl = $script:feedUrl; static = @{ assetBaseUrl = "https://updates.example.invalid/{version}/" }
      }
      $path = Join-Path (Split-Path -Parent $script:manifestPath) ("pester-static-" + [guid]::NewGuid().ToString("N") + ".json")
      try {
        $manifest | ConvertTo-Json -Depth 20 | Set-Content -Path $path -Encoding utf8
        @(Test-GpManifestSchema -Path $path) | Should -BeNullOrEmpty
      } finally {
        Remove-Item -Force $path -ErrorAction SilentlyContinue
      }
    }

    It "refuses <Name>" -ForEach @(
      @{ Name = "no base URL"; Url = ""; Issue = "*Missing required string: updates.static.assetBaseUrl*" }
      @{ Name = "plain http"; Url = "http://updates.example.invalid/{version}/"; Issue = "*full https:// URL*" }
      @{ Name = "a password in the URL"; Url = "https://user:secret@updates.example.invalid/{version}/"; Issue = "*user name or password*" }
      @{ Name = "a query"; Url = "https://updates.example.invalid/{version}/?token=x"; Issue = "*query*" }
      @{ Name = "one folder for every version"; Url = "https://updates.example.invalid/files/"; Issue = "*must contain {version} or {tag}*" }
      @{ Name = "an unknown token"; Url = "https://updates.example.invalid/{version}/{arch}/"; Issue = "*unknown token*" }
    ) {
      $context = New-GpStaticContext -AssetBaseUrl $Url
      $issues = @(Test-GpManifest -Manifest $context.Manifest)
      # -like would read a [ in the pattern, not a {, as special.
      @($issues | Where-Object { $_ -like $Issue }).Count | Should -Be 1 -Because ($issues -join "; ")
    }

    It "refuses a feed URL that isn't https" {
      $context = New-GpStaticContext
      $context.Manifest["updates"]["feedUrl"] = "http://updates.example.invalid/stable.json"
      @(@(Test-GpManifest -Manifest $context.Manifest) | Where-Object { $_ -like "*feed URL for backend 'appimage'*https*" }).Count | Should -Be 1
    }
  }

  Context "package output" {
    It "builds every URL from the base URL" {
      $context = New-GpStaticContext -Notes "https://updates.example.invalid/app/notes/{version}.html"
      $context.Manifest["package"]["version"] = "1.2.3+b4"
      $settings = Get-GpUpdateSettings -Context $context -Backend "appimage"
      Get-GpUpdateAssetUrl -UpdateSettings $settings -AssetName "My App.AppImage" |
        Should -Be "https://updates.example.invalid/app/files/1.2.3%2Bb4/My%20App.AppImage"
      $settings.GitHub.ReleaseNotesUrl | Should -Be "https://updates.example.invalid/app/notes/1.2.3%2Bb4.html"
      $settings.FeedUrl | Should -Be $script:feedUrl
    }

    It "names no GitHub address in the runtime config or the feed" {
      $root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-static-" + [guid]::NewGuid().ToString("N"))
      try {
        $context = New-GpStaticContext
        $configPath = Write-GpUpdateRuntimeConfig -Context $context -Backend "appimage" -MetadataRoot (Join-Path $root "metadata")
        $feedPath = Write-GpUpdateFeedDocument -Context $context -Backend "appimage" -ArtifactPath (Join-Path $root "App.AppImage") -Assets @([ordered]@{ name = "App.AppImage" })
        foreach ($path in @($configPath, $feedPath)) {
          Get-Content -Raw -Path $path | Should -Not -Match "github"
          (Get-GpJsonFile -Path $path) | Should -Not -BeNullOrEmpty
        }
        $config = Get-GpJsonFile -Path $configPath
        $config["updates"]["provider"] | Should -Be "static-https-feed"
        $config["updates"]["releaseNotesUrl"] | Should -BeNullOrEmpty
        (Get-GpJsonFile -Path $feedPath)["source"]["static"]["assetBaseUrl"] | Should -Be "https://updates.example.invalid/app/files/0.1.0/"
      } finally {
        Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
      }
    }

    It "leaves the GitHub provider's URLs and config as they were" {
      $root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-static-" + [guid]::NewGuid().ToString("N"))
      try {
        $github = @{ owner = "example-org"; repo = "app"; tagPattern = "v{version}" }
        foreach ($updates in @(@{ provider = "github-release-feed"; github = $github }, @{ github = $github })) {
          $context = New-GpUpdatesContext -Updates $updates
          $settings = Get-GpUpdateSettings -Context $context -Backend "appimage"
          Get-GpUpdateAssetUrl -UpdateSettings $settings -AssetName "App.AppImage" |
            Should -Be "https://github.com/example-org/app/releases/download/v0.1.0/App.AppImage"
          $config = Get-GpJsonFile -Path (Write-GpUpdateRuntimeConfig -Context $context -Backend "appimage" -MetadataRoot (Join-Path $root "metadata"))
          $config["updates"]["provider"] | Should -Be "github-release-feed"
          $config["updates"]["releaseNotesUrl"] | Should -Be "https://github.com/example-org/app/releases/tag/v0.1.0"
          $config["updates"]["github"]["owner"] | Should -Be "example-org"
          $config["updates"].Contains("static") | Should -BeFalse
        }
      } finally {
        Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
      }
    }
  }

  Context "publish-static-updates.ps1" {
    BeforeAll {
      # macOS ships LibreSSL as openssl, which can't sign with Ed25519.
      $script:canSign = $false
      if ($null -ne (Get-Command openssl -ErrorAction SilentlyContinue)) {
        $script:canSign = ([string](& openssl version)) -match '^OpenSSL [3-9]'
      }

      # Signs a file's bytes with a throwaway key made for the test.
      function Get-GpTestSignature {
        param([string]$KeyPath, [string]$Path)
        $out = "$Path.sig"
        & openssl pkeyutl -sign -inkey $KeyPath -rawin -in $Path -out $out
        if ($LASTEXITCODE -ne 0) { throw "openssl couldn't sign $Path" }
        $signature = [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($out))
        Remove-Item -Force $out
        return $signature
      }

      # Writes a signed one-file release into $Folder and returns its feed.
      function New-GpTestRelease {
        param([string]$Folder, [string]$Version = "1.2.3", [string]$Content = "app one", [string]$SignedChannel = "stable", [scriptblock]$Change)

        New-Item -ItemType Directory -Force -Path $Folder | Out-Null
        $name = "App-$Version.AppImage"
        $file = Join-Path $Folder $name
        [System.IO.File]::WriteAllText($file, $Content)
        $sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $file).Hash.ToLowerInvariant()
        $message = Join-Path $Folder "message.bin"
        [System.IO.File]::WriteAllText($message, "gnustep-packager-update-v1`ncom.example.App`n$Version`n$SignedChannel`nlinux-x64`n$sha256")
        $document = [ordered]@{
          formatVersion = 1
          provider = "static-https-feed"
          channel = "stable"
          feedUrl = $script:feedUrl
          package = [ordered]@{ id = "com.example.App"; version = $Version }
          releases = @([ordered]@{ version = $Version; assets = @([ordered]@{
            backend = "appimage"; platform = "linux-x64"; kind = "appimage"; name = $name
            url = "https://updates.example.invalid/app/files/$Version/$name"
            sha256 = $sha256; sizeBytes = (Get-Item $file).Length
            edSignature = Get-GpTestSignature -KeyPath $script:keyPath -Path $file
            versionSignature = Get-GpTestSignature -KeyPath $script:keyPath -Path $message
          }) })
        }
        if ($null -ne $Change) { & $Change $document }
        $feed = Join-Path $Folder "feed.json"
        $document | ConvertTo-Json -Depth 20 | Set-Content -Path $feed -Encoding utf8
        return $feed
      }

      function Publish-GpTestRelease {
        param([string]$Feed, [hashtable]$More = @{})
        & $script:publishScript -Feed $Feed -PublicEDKey $script:publicKey -SiteRoot $script:site -SiteUrl "https://updates.example.invalid/app" @More 6>$null 3>$null
      }

      function Get-GpSiteFiles {
        return [string[]]@(Get-ChildItem -Recurse -File -Force -LiteralPath $script:site | ForEach-Object { [System.IO.Path]::GetRelativePath($script:site, $_.FullName).Replace("\", "/") } | Sort-Object)
      }
    }

    BeforeEach {
      $script:root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-static-" + [guid]::NewGuid().ToString("N"))
      $script:site = Join-Path $script:root "site"
      New-Item -ItemType Directory -Force -Path $script:site | Out-Null
      if ($script:canSign) {
        $script:keyPath = Join-Path $script:root "key.pem"
        & openssl genpkey -algorithm ed25519 -out $script:keyPath
        $der = Join-Path $script:root "public.der"
        & openssl pkey -in $script:keyPath -pubout -outform DER -out $der
        $script:publicKey = [Convert]::ToBase64String([byte[]]([System.IO.File]::ReadAllBytes($der)[-32..-1]))
      }
    }

    AfterEach {
      Remove-Item -Recurse -Force $script:root -ErrorAction SilentlyContinue
    }

    It "publishes a release, keeps the old feed, and can be run again" {
      if (-not $script:canSign) { Set-ItResult -Skipped -Because "OpenSSL 3 isn't installed"; return }
      $first = New-GpTestRelease -Folder (Join-Path $script:root "one")
      Publish-GpTestRelease -Feed $first
      Get-GpSiteFiles | Should -Be @("files/1.2.3/App-1.2.3.AppImage", "linux/stable.json")
      Get-Content -Raw (Join-Path $script:site "linux/stable.json") | Should -Be (Get-Content -Raw $first)
      Publish-GpTestRelease -Feed $first

      $second = New-GpTestRelease -Folder (Join-Path $script:root "two") -Version "1.3.0" -Content "app two"
      Publish-GpTestRelease -Feed $second
      Get-GpSiteFiles | Should -Be @("files/1.2.3/App-1.2.3.AppImage", "files/1.3.0/App-1.3.0.AppImage", "linux/stable.json", "linux/stable.json.previous")
      Get-Content -Raw (Join-Path $script:site "linux/stable.json") | Should -Be (Get-Content -Raw $second)
      Get-Content -Raw (Join-Path $script:site "linux/stable.json.previous") | Should -Be (Get-Content -Raw $first)

      { Publish-GpTestRelease -Feed $first } | Should -Throw "*-AllowOlderFeed*"
      Publish-GpTestRelease -Feed $first -More @{ AllowOlderFeed = $true }
      Get-Content -Raw (Join-Path $script:site "linux/stable.json") | Should -Be (Get-Content -Raw $first)
    }

    It "writes nothing with -CheckOnly" {
      if (-not $script:canSign) { Set-ItResult -Skipped -Because "OpenSSL 3 isn't installed"; return }
      Publish-GpTestRelease -Feed (New-GpTestRelease -Folder (Join-Path $script:root "one")) -More @{ CheckOnly = $true }
      Get-GpSiteFiles | Should -BeNullOrEmpty
    }

    It "never replaces a published file, and then leaves the feed alone" {
      if (-not $script:canSign) { Set-ItResult -Skipped -Because "OpenSSL 3 isn't installed"; return }
      $first = New-GpTestRelease -Folder (Join-Path $script:root "one")
      Publish-GpTestRelease -Feed $first
      $rebuilt = New-GpTestRelease -Folder (Join-Path $script:root "two") -Content "same version, other bytes"
      { Publish-GpTestRelease -Feed $rebuilt } | Should -Throw "*Already published with different content*"
      Get-Content -Raw (Join-Path $script:site "files/1.2.3/App-1.2.3.AppImage") | Should -Be "app one"
      Get-Content -Raw (Join-Path $script:site "linux/stable.json") | Should -Be (Get-Content -Raw $first)
    }

    It "refuses <Name> and writes nothing" -ForEach @(
      @{ Name = "a missing signature"; Message = "*edSignature is missing*"; Change = { param($d) $d["releases"][0]["assets"][0].Remove("edSignature") } }
      @{ Name = "a signature of something else"; Message = "*edSignature isn't valid*"; Change = { param($d) $a = $d["releases"][0]["assets"][0]; $a["edSignature"] = $a["versionSignature"] } }
      @{ Name = "a relabelled version"; Message = "*versionSignature isn't valid*"; Change = { param($d) $d["releases"][0]["version"] = "9.9.9" } }
      @{ Name = "a wrong SHA-256"; Message = "*No file named*"; Change = { param($d) $d["releases"][0]["assets"][0]["sha256"] = "0" * 64 } }
      @{ Name = "a file URL on another server"; Message = "*isn't below*"; Change = { param($d) $d["releases"][0]["assets"][0]["url"] = "https://other.example.invalid/app/files/App-1.2.3.AppImage" } }
      @{ Name = "a file URL that climbs out"; Message = "*won't write*"; Change = { param($d) $d["releases"][0]["assets"][0]["url"] = "https://updates.example.invalid/app/..%2F..%2FApp-1.2.3.AppImage" } }
      @{ Name = "a GitHub feed"; Message = "*provider*"; Change = { param($d) $d["provider"] = "github-release-feed" } }
    ) {
      if (-not $script:canSign) { Set-ItResult -Skipped -Because "OpenSSL 3 isn't installed"; return }
      $feed = New-GpTestRelease -Folder (Join-Path $script:root "one") -Change $Change
      { Publish-GpTestRelease -Feed $feed } | Should -Throw $Message
      Get-GpSiteFiles | Should -BeNullOrEmpty
    }

    It "refuses a versionSignature for another channel" {
      if (-not $script:canSign) { Set-ItResult -Skipped -Because "OpenSSL 3 isn't installed"; return }
      $feed = New-GpTestRelease -Folder (Join-Path $script:root "one") -SignedChannel "beta"
      { Publish-GpTestRelease -Feed $feed } | Should -Throw "*versionSignature isn't valid for channel 'stable'*"
      Get-GpSiteFiles | Should -BeNullOrEmpty
    }
  }
}
