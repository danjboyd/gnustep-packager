<#
.SYNOPSIS
Collects the source code of the open-source libraries in a package.

.DESCRIPTION
Reads the provenance files of finished packages, downloads the exact source of
each library's package and of the AppImage launcher, and writes it all to one
archive to publish beside the release. SOURCES.md in the archive lists what is
in it, and which libraries it has no source for.

Sources come from MSYS2 (Windows), Launchpad (Ubuntu), snapshot.debian.org
(Debian) and GitHub (the launcher). They don't have what gnustep-cli-new builds
or patches itself: those GNUstep libraries are listed as missing.

.PARAMETER Provenance
The <artifact>.provenance.json files. One archive can cover several packages.

.PARAMETER OutputPath
The archive to write, such as dist/MyApp-1.2.3-sources.tar.

.PARAMETER AllowMissing
Writes the archive although some sources are missing. Without it that's an
error, after the list of what is missing.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)]
  [string[]]$Provenance,
  [Parameter(Mandatory = $true)]
  [string]$OutputPath,
  [switch]$AllowMissing,
  [string]$Msys2SourceUrl = "https://repo.msys2.org/mingw/sources",
  [string]$LaunchpadUrl = "https://api.launchpad.net/1.0",
  [string]$DebianSnapshotUrl = "https://snapshot.debian.org",
  [string]$LauncherUrl = "https://github.com/AppImage/type2-runtime"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib/core.ps1")

# A toolchain may have built these itself, or with its own patches under MSYS2's
# version number. Then the source of that version is not theirs, so they need
# the provenance file's word that the library is MSYS2's own build.
$toolchainBuilds = '^(mingw-w64-)?(gnustep-|libobjc2|libdispatch)'

function Get-GpJsonFromUrl {
  param([string]$Uri)

  $path = Join-Path $workRoot "answer.json"
  Save-GpDownload -Uri $Uri -Path $path
  return Get-Content -Raw -LiteralPath $path | ConvertFrom-Json -AsHashtable
}

# The launcher's own source, and the libraries its build script downloads.
function Get-GpLauncherSourceFiles {
  param([string]$Commit)

  $scriptPath = Join-Path $workRoot "install-dependencies.sh"
  Save-GpDownload -Uri "$LauncherUrl/raw/$Commit/scripts/common/install-dependencies.sh" -Path $scriptPath
  $text = Get-Content -Raw -LiteralPath $scriptPath
  $downloads = @([regex]::Matches($text, '(?m)^\s*wget\s+"?(https?://[^\s"]+)"?\s*\r?\n\s*echo\s+"([0-9a-f]{64})\s+([^\s"]+)"'))
  # A script written another way must not pass as one with fewer libraries.
  if ($downloads.Count -eq 0 -or $downloads.Count -ne [regex]::Matches($text, '\b(wget|curl|git clone)\b').Count) {
    throw "its build script lists its libraries in an unknown way"
  }
  @{ Name = "type2-runtime-$Commit.tar.gz"; Url = "$LauncherUrl/archive/$Commit.tar.gz" }
  foreach ($download in $downloads) {
    @{ Name = $download.Groups[3].Value; Url = $download.Groups[1].Value; Sha256 = $download.Groups[2].Value }
  }
}

# A source package's files: each a name, a URL and, if the site gives one, a hash.
function Get-GpSourceFiles {
  param([string]$Distribution, [string]$Package, [string]$Version)

  if ($Distribution -eq "appimage") { return @(Get-GpLauncherSourceFiles -Commit $Version) }
  $name = [System.Uri]::EscapeDataString($Package)
  $exact = [System.Uri]::EscapeDataString($Version)
  if ($Distribution -eq "msys2") {
    # MSYS2 writes an epoch as "1~2.0-1", since a file name can't have a colon.
    $file = "$Package-$($Version -replace ':', '~').src.tar.zst"
    return @(@{ Name = $file; Url = "$Msys2SourceUrl/$([System.Uri]::EscapeDataString($file))" })
  }
  if ($Distribution -eq "ubuntu") {
    $found = Get-GpJsonFromUrl "$LaunchpadUrl/ubuntu/+archive/primary?ws.op=getPublishedSources&exact_match=true&source_name=$name&version=$exact"
    if (@($found["entries"]).Count -eq 0) { throw "Launchpad has no $Package $Version." }
    $urls = Get-GpJsonFromUrl "$($found["entries"][0]["self_link"])?ws.op=sourceFileUrls"
    return @($urls | ForEach-Object { @{ Name = [System.Uri]::UnescapeDataString(([string]$_).Split("/")[-1]); Url = [string]$_ } })
  }
  $found = Get-GpJsonFromUrl "$DebianSnapshotUrl/mr/package/$name/$exact/srcfiles?fileinfo=1"
  return @(foreach ($entry in $found["result"]) {
    $info = @($found["fileinfo"][$entry["hash"]])[0]
    @{ Name = [string]$info["name"]; Url = "$DebianSnapshotUrl/file/$($entry["hash"])"; Sha1 = [string]$entry["hash"] }
  })
}

$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
$workRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-sources-" + [guid]::NewGuid().ToString("N"))
$treeName = [System.IO.Path]::GetFileNameWithoutExtension($output)
$tree = Ensure-GpDirectory -Path (Join-Path $workRoot $treeName)

try {
  # "<distribution> <package> <version>" -> the libraries built from it.
  $wanted = [ordered]@{}
  $missing = [System.Collections.Generic.List[string]]::new()
  $artifacts = [System.Collections.Generic.List[string]]::new()
  foreach ($path in $Provenance) {
    $document = Get-Content -Raw -LiteralPath $path | ConvertFrom-Json -AsHashtable
    if (-not $document.Contains("runtimeLibraries")) {
      throw "$path has no runtimeLibraries. Build the package with gnustep-packager v0.1.31 or later."
    }
    $artifact = [string]$document["artifact"]["name"]
    $artifacts.Add($artifact) | Out-Null
    $distribution = if ($document["backend"] -eq "msi") { "msys2" } else { ([string]$document["distribution"]).Split(" ")[0] }
    if ($document["backend"] -eq "appimage") {
      $commit = [string]$document["launcherCommit"]
      if ($commit) {
        $wanted["appimage type2-runtime $commit"] = @{ Distribution = "appimage"; Package = "type2-runtime"; Version = $commit; Libraries = @("AppImage launcher") }
      } else {
        $missing.Add("the launcher at the start of $artifact`: the provenance file doesn't say which commit it is from. It has libfuse built in") | Out-Null
      }
    }
    foreach ($library in @($document["runtimeLibraries"])) {
      $file = [System.IO.Path]::GetFileName([string]$library["path"])
      $package = [string]$library["sourcePackage"]
      if (-not $package) {
        $missing.Add("$file in $artifact`: the build found no package it is from") | Out-Null
      } elseif ($library["origin"] -eq "toolchain" -and $package -match $toolchainBuilds -and $library["msys2Build"] -ne $true) {
        $missing.Add("$file in $artifact`: from the GNUstep toolchain, which may have built it with its own patches") | Out-Null
      } elseif ($distribution -notin @("msys2", "ubuntu", "debian")) {
        $missing.Add("$file in $artifact`: no known source site for '$distribution'") | Out-Null
      } else {
        $key = "$distribution $package $($library["sourceVersion"])"
        if (-not $wanted.Contains($key)) {
          $wanted[$key] = @{ Distribution = $distribution; Package = $package; Version = [string]$library["sourceVersion"]; Libraries = [System.Collections.Generic.SortedSet[string]]::new() }
        }
        $wanted[$key].Libraries.Add($file) | Out-Null
      }
    }
  }

  $included = [System.Collections.Generic.List[string]]::new()
  foreach ($key in $wanted.Keys) {
    $source = $wanted[$key]
    $libraries = [string]::Join(", ", $source.Libraries)
    Write-Host "Source of $key ($libraries)"
    $folder = $null
    try {
      $files = @(Get-GpSourceFiles -Distribution $source.Distribution -Package $source.Package -Version $source.Version)
      if ($files.Count -eq 0) { throw "the site lists no files" }
      # The names come from a web site: they must stay inside the folder.
      $folderName = "$($source.Package)-$($source.Version)" -replace '[^A-Za-z0-9.+~_-]', '_'
      $folder = Ensure-GpDirectory -Path (Join-Path (Join-Path $tree $source.Distribution) $folderName)
      foreach ($file in $files) {
        if ($file.Name -notmatch '^[A-Za-z0-9][A-Za-z0-9.+~:_-]*$') { throw "unexpected file name '$($file.Name)'" }
        $target = Join-Path $folder ($file.Name -replace ':', '_')
        Save-GpDownload -Uri $file.Url -Path $target
        if ($file["Sha1"] -and (Get-FileHash -Algorithm SHA1 -LiteralPath $target).Hash -ne $file["Sha1"]) { throw "$($file.Name) doesn't match its hash" }
        if ($file["Sha256"] -and (Get-FileHash -Algorithm SHA256 -LiteralPath $target).Hash -ne $file["Sha256"]) { throw "$($file.Name) doesn't match its hash" }
      }
      $included.Add("- $($source.Package) $($source.Version) ($($source.Distribution)): $libraries") | Out-Null
    } catch {
      # Nothing half-fetched or altered goes in the archive.
      if ($null -ne $folder) { Remove-Item -Recurse -Force -LiteralPath $folder }
      $missing.Add("$libraries`: $($source.Package) $($source.Version) could not be fetched ($($_.Exception.Message))") | Out-Null
    }
  }

  $report = @("# Source code of the libraries in $([string]::Join(', ', $artifacts))", "")
  if ($included.Count -gt 0) { $report += @("Exactly the versions in those packages, as their distributions publish them.", "") + $included.ToArray() }
  if ($missing.Count -gt 0) { $report += @("", "## Not in this archive", "") + @($missing | ForEach-Object { "- $_" }) }
  [System.IO.File]::WriteAllText((Join-Path $tree "SOURCES.md"), ([string]::Join("`n", $report) + "`n"))

  if ($missing.Count -gt 0) {
    $summary = "$($missing.Count) source(s) are missing:`n" + [string]::Join("`n", $missing)
    if (-not $AllowMissing) { throw "$summary`nNo archive was written. Add those sources yourself, or pass -AllowMissing." }
    Write-Warning $summary -WarningAction Continue
  }
  # Not compressed: the sources already are.
  Ensure-GpDirectory -Path (Split-Path -Parent $output) | Out-Null
  [System.Formats.Tar.TarFile]::CreateFromDirectory($tree, $output, $true)
  Write-Host "Wrote $output ($($included.Count) source packages, $($missing.Count) missing)."
} finally {
  Remove-Item -Recurse -Force -LiteralPath $workRoot -ErrorAction SilentlyContinue
}
