<#
.SYNOPSIS
Puts one signed release and its update feed into a web server's folder.

.DESCRIPTION
For apps that use the static-https-feed update provider. The script only works
on local folders: it never uploads, signs or contacts a server.

It reads a signed update feed, finds each file the feed lists, and checks its
size, its SHA-256, and its edSignature and versionSignature against the app's
public key. Only when every check passes does it write anything:

1. It copies the files to the paths their URLs name. A file that is already
   there with the same bytes is kept. One with different bytes is an error,
   and nothing is written.
2. It puts the feed in place last, by renaming it over the old one, so a client
   never sees a feed whose files are missing. The old feed is kept beside it as
   <feed>.previous.

Run it for one feed at a time. It needs OpenSSL 3 for the signature checks.

.PARAMETER Feed
The signed feed. To publish several architectures, merge their feeds with
merge-update-feeds.ps1 first.

.PARAMETER PublicEDKey
The manifest's updates.publicEDKey.

.PARAMETER SiteRoot
The local folder that the web server serves as SiteUrl. It must exist.

.PARAMETER SiteUrl
The https URL of SiteRoot. The feed's own URL and every file's URL must be
below it.

.PARAMETER FilesRoot
Where the packaged files are. The feed's folder if left out.

.PARAMETER AllowOlderFeed
Allow replacing a feed with one whose newest version is older. This only stops
offering the newer version: an app never installs an older one.

.PARAMETER CheckOnly
Make every check, but write nothing.

.EXAMPLE
pwsh scripts/publish-static-updates.ps1 -Feed dist/MyApp-1.2.3-x86_64.update-feed.json `
  -PublicEDKey $publicKey -SiteRoot /srv/updates -SiteUrl https://updates.example.invalid/
#>
param(
  [Parameter(Mandatory = $true)]
  [string]$Feed,
  [Parameter(Mandatory = $true)]
  [string]$PublicEDKey,
  [Parameter(Mandatory = $true)]
  [string]$SiteRoot,
  [Parameter(Mandatory = $true)]
  [string]$SiteUrl,
  [string[]]$FilesRoot,
  [string]$OpenSsl = "openssl",
  [switch]$AllowOlderFeed,
  [switch]$CheckOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib/core.ps1")

function ConvertFrom-GpBase64 {
  param([object]$Value, [int]$Length, [string]$What)

  $bytes = $null
  if (($Value -is [string]) -and -not [string]::IsNullOrWhiteSpace($Value)) {
    try { $bytes = [Convert]::FromBase64String($Value) } catch { $bytes = $null }
  }
  if ($null -eq $bytes -or $bytes.Length -ne $Length) {
    throw "$What is missing or isn't $Length bytes in base64."
  }
  return ,$bytes
}

# True if the Ed25519 signature of the file's bytes is valid.
function Test-GpEd25519Signature {
  param([string]$WorkRoot, [byte[]]$PublicKey, [byte[]]$Signature, [string]$Path)

  # An Ed25519 public key in DER is this fixed prefix and the 32 key bytes.
  $der = [byte[]]([Convert]::FromHexString("302a300506032b6570032100") + $PublicKey)
  $keyPath = Join-Path $WorkRoot "key.pem"
  $signaturePath = Join-Path $WorkRoot "signature.bin"
  [System.IO.File]::WriteAllText($keyPath, "-----BEGIN PUBLIC KEY-----`n$([Convert]::ToBase64String($der))`n-----END PUBLIC KEY-----`n")
  [System.IO.File]::WriteAllBytes($signaturePath, $Signature)
  $PSNativeCommandUseErrorActionPreference = $false
  & $OpenSsl pkeyutl -verify -pubin -inkey $keyPath -rawin -in $Path -sigfile $signaturePath 2>&1 | Out-Null
  return ($LASTEXITCODE -eq 0)
}

# The local path a URL below SiteUrl is served from.
function Resolve-GpSitePath {
  param([object]$Url, [string]$What)

  $problem = Get-GpStaticUrlProblem -Url ([string]$Url)
  if ($null -ne $problem) { throw "$What $problem" }
  $absolute = ([System.Uri][string]$Url).AbsoluteUri
  if (-not $absolute.StartsWith($siteBase, [System.StringComparison]::Ordinal)) {
    throw "$What isn't below $siteBase`: $absolute"
  }
  $path = $siteRootPath
  foreach ($part in $absolute.Substring($siteBase.Length).Split("/")) {
    $segment = [System.Uri]::UnescapeDataString($part)
    # A leading dot also covers "." and "..", and this script's temporary files.
    if ([string]::IsNullOrWhiteSpace($segment) -or $segment.StartsWith(".") -or $segment -match '[/\\:\x00-\x1f]') {
      throw "$What has a path this script won't write: $absolute"
    }
    $path = Join-Path $path $segment
  }
  return $path
}

function Read-GpFeed {
  param([string]$Path)
  return (Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable)
}

# The newest release's version as [version], or null if any isn't plain numbers.
function Get-GpNewestPlainVersion {
  param([System.Collections.IDictionary]$Document)

  $newest = $null
  foreach ($release in @($Document["releases"])) {
    $text = [string]$release["version"]
    if ($text -notmatch '^\d{1,9}(\.\d{1,9}){1,3}$') { return $null }
    # Fill in missing parts: [version] counts 1.2 as older than 1.2.0.
    $version = [version](($text + ".0.0.0").Split(".")[0..3] -join ".")
    if ($null -eq $newest -or $version -gt $newest) { $newest = $version }
  }
  return $newest
}

$problem = Get-GpStaticUrlProblem -Url $SiteUrl
if ($null -ne $problem) { throw "SiteUrl $problem" }
$siteBase = ([System.Uri]$SiteUrl).AbsoluteUri.TrimEnd("/") + "/"
$siteRootPath = (Resolve-Path -LiteralPath $SiteRoot).ProviderPath
if (-not (Test-Path -LiteralPath $siteRootPath -PathType Container)) { throw "SiteRoot isn't a folder: $siteRootPath" }
$feedSource = (Resolve-Path -LiteralPath $Feed).ProviderPath
$roots = @(if ($FilesRoot) { $FilesRoot } else { Split-Path -Parent $feedSource })
$publicKey = ConvertFrom-GpBase64 -Value $PublicEDKey -Length 32 -What "PublicEDKey"
if ($null -eq (Get-Command $OpenSsl -ErrorAction SilentlyContinue)) {
  throw "OpenSSL 3 is needed to check the signatures, and '$OpenSsl' wasn't found."
}

$document = Read-GpFeed -Path $feedSource
if ([string]$document["provider"] -ne "static-https-feed") {
  throw "The feed's provider is '$($document["provider"])', not 'static-https-feed'."
}
$channel = [string]$document["channel"]
$packageId = [string]$document["package"]["id"]
$releases = @($document["releases"])
if ($releases.Count -eq 0) { throw "The feed has no releases." }
$issues = @(Test-GpUpdateFeedAssets -Feed $document)
if ($issues.Count -gt 0) { throw ("The feed would mislead clients:`n" + ($issues -join "`n")) }

$workRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-publish-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $workRoot | Out-Null
$temporaryFiles = [System.Collections.Generic.List[string]]::new()
try {
  # The published test vector (docs/update-feed-contract.md) tells an OpenSSL
  # that can't check Ed25519 from a wrong signature.
  $probePath = Join-Path $workRoot "probe.bin"
  [System.IO.File]::WriteAllText($probePath, "not really an installer")
  $probeKey = [Convert]::FromBase64String("Ll6BcPIwCiJWeu8fUhAG52rU62luKpZdTNsdJBfgxIs=")
  $probeSignature = [Convert]::FromBase64String("OontQOUseqhwI8bs9WutMZpDP8CsAJ7VAmIO0CC3B40C29NAXAk7mHaLJVtbDOQxK+tUxuneXomb1b8VAoQ7Bw==")
  if (-not (Test-GpEd25519Signature -WorkRoot $workRoot -PublicKey $probeKey -Signature $probeSignature -Path $probePath)) {
    throw "'$OpenSsl' can't check Ed25519 signatures. OpenSSL 3 is needed."
  }

  # Check everything before writing anything.
  $files = [ordered]@{}
  $addFile = {
    param($Entry, [string]$What)

    $name = [string]$Entry["name"]
    $sha256 = [string]$Entry["sha256"]
    if ($sha256 -cnotmatch '^[0-9a-f]{64}$') { throw "$What has no lowercase SHA-256." }
    $target = Resolve-GpSitePath -Url $Entry["url"] -What "$What's URL"
    if ([System.IO.Path]::GetFileName($target) -cne $name) { throw "$What's URL ends in another name than '$name'." }
    $source = $null
    foreach ($root in $roots) {
      $candidate = Join-Path $root $name
      if ((Test-Path -LiteralPath $candidate -PathType Leaf) -and (Get-GpFileSha256 -Path $candidate) -eq $sha256) {
        $source = (Resolve-Path -LiteralPath $candidate).ProviderPath
        break
      }
    }
    if ($null -eq $source) { throw "No file named '$name' with the feed's SHA-256 in: $($roots -join ', ')" }
    if ($Entry.Contains("sizeBytes") -and [int64]$Entry["sizeBytes"] -ne (Get-Item -LiteralPath $source).Length) {
      throw "$What's sizeBytes doesn't match the file."
    }
    if ($files.Contains($target) -and $files[$target].Sha256 -ne $sha256) { throw "The feed names two different files at $target." }
    if (Test-Path -LiteralPath $target) {
      if (-not (Test-Path -LiteralPath $target -PathType Leaf) -or (Get-GpFileSha256 -Path $target) -ne $sha256) {
        throw "Already published with different content, so nothing was written: $target. Give the new files a new version."
      }
    }
    $files[$target] = [pscustomobject]@{ Source = $source; Sha256 = $sha256 }
    return $source
  }

  foreach ($release in $releases) {
    $version = [string]$release["version"]
    $assets = @($release["assets"])
    if ($assets.Count -eq 0) { throw "Release $version has no files." }
    foreach ($asset in $assets) {
      $what = "Release $version's '$($asset["name"])'"
      $source = & $addFile $asset $what
      $edSignature = ConvertFrom-GpBase64 -Value $asset["edSignature"] -Length 64 -What "$what`: edSignature"
      $versionSignature = ConvertFrom-GpBase64 -Value $asset["versionSignature"] -Length 64 -What "$what`: versionSignature"
      $parts = @($packageId, $version, $channel, [string]$asset["platform"], [string]$asset["sha256"])
      if (@($parts | Where-Object { [string]::IsNullOrWhiteSpace($_) -or $_ -match '[\r\n]' }).Count -gt 0) {
        throw "$what`: the package id, version, channel and platform must each be one line of text."
      }
      $messagePath = Join-Path $workRoot "message.bin"
      [System.IO.File]::WriteAllText($messagePath, ((@("gnustep-packager-update-v1") + $parts) -join "`n"))
      if (-not (Test-GpEd25519Signature -WorkRoot $workRoot -PublicKey $publicKey -Signature $edSignature -Path $source)) {
        throw "$what`: edSignature isn't valid for the file and this public key."
      }
      if (-not (Test-GpEd25519Signature -WorkRoot $workRoot -PublicKey $publicKey -Signature $versionSignature -Path $messagePath)) {
        throw "$what`: versionSignature isn't valid for channel '$channel', version '$version', platform '$($asset["platform"])' and this public key."
      }
      if ($asset["zsync"] -is [System.Collections.IDictionary]) {
        & $addFile $asset["zsync"] "$what`: the zsync file" | Out-Null
      }
    }
  }
  if ($document["package"]["icon"] -is [System.Collections.IDictionary]) {
    & $addFile $document["package"]["icon"] "The icon" | Out-Null
  }

  $feedTarget = Resolve-GpSitePath -Url $document["feedUrl"] -What "The feed's feedUrl"
  if ($files.Contains($feedTarget)) { throw "The feed and a packaged file have the same URL: $feedTarget" }
  $hadFeed = Test-Path -LiteralPath $feedTarget
  if ($hadFeed) {
    $current = Read-GpFeed -Path $feedTarget
    if ([string]$current["package"]["id"] -ne $packageId -or [string]$current["channel"] -ne $channel) {
      throw "The published feed is for package '$($current["package"]["id"])', channel '$($current["channel"])', not '$packageId', '$channel': $feedTarget"
    }
    $oldVersion = Get-GpNewestPlainVersion -Document $current
    $newVersion = Get-GpNewestPlainVersion -Document $document
    if ($null -eq $oldVersion -or $null -eq $newVersion) {
      Write-Warning "Can't tell whether this feed is newer than the published one: a version isn't plain numbers."
    } elseif ($newVersion -lt $oldVersion -and -not $AllowOlderFeed) {
      throw "The published feed offers $oldVersion and this one only $newVersion. Use -AllowOlderFeed to stop offering the newer version."
    }
  }

  if ($CheckOnly) {
    Write-Host ("Checked {0} file(s) and the feed. Nothing was written." -f $files.Count)
    return
  }

  foreach ($target in $files.Keys) {
    if (Test-Path -LiteralPath $target) {
      Write-Host "Already published: $target"
      continue
    }
    $folder = Split-Path -Parent $target
    New-Item -ItemType Directory -Force -Path $folder | Out-Null
    $temporary = Join-Path $folder (".gp-publish-" + [guid]::NewGuid().ToString("N"))
    $temporaryFiles.Add($temporary)
    Copy-Item -LiteralPath $files[$target].Source -Destination $temporary
    if ((Get-GpFileSha256 -Path $temporary) -ne $files[$target].Sha256) { throw "The copy of $target doesn't match. The feed wasn't changed." }
    # Fails if the file has appeared since the check.
    [System.IO.File]::Move($temporary, $target)
    Write-Host "Published: $target"
  }

  $feedFolder = Split-Path -Parent $feedTarget
  New-Item -ItemType Directory -Force -Path $feedFolder | Out-Null
  $temporary = Join-Path $feedFolder (".gp-publish-" + [guid]::NewGuid().ToString("N"))
  $temporaryFiles.Add($temporary)
  Copy-Item -LiteralPath $feedSource -Destination $temporary
  if ((Get-GpFileSha256 -Path $temporary) -ne (Get-GpFileSha256 -Path $feedSource)) { throw "The copy of the feed doesn't match. The feed wasn't changed." }
  if ($hadFeed) { Copy-Item -LiteralPath $feedTarget -Destination "$feedTarget.previous" -Force }
  [System.IO.File]::Move($temporary, $feedTarget, $true)
  Write-Host "Published the feed: $feedTarget"
} finally {
  foreach ($temporary in $temporaryFiles) {
    if (Test-Path -LiteralPath $temporary) { Remove-Item -Force -LiteralPath $temporary }
  }
  Remove-Item -Recurse -Force -LiteralPath $workRoot -ErrorAction SilentlyContinue
}
