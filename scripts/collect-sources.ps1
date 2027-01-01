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
or patches itself. For those GNUstep libraries, give the toolchain's own source
archive with -ToolchainSources; without it they are listed as missing.

.PARAMETER Provenance
The <artifact>.provenance.json files. One archive can cover several packages.

.PARAMETER OutputPath
The archive to write, such as dist/MyApp-1.2.3-sources.tar.

.PARAMETER ToolchainSources
The SOURCES.json of the GNUstep toolchains the packages were built with. Each
needs its archive in the same folder. A library is matched by its SHA-256 or
build ID, never by version. docs/compliance-notices.md has the format.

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
  [string[]]$ToolchainSources = @(),
  [switch]$AllowMissing,
  [string]$Msys2SourceUrl = "https://repo.msys2.org/mingw/sources",
  [string]$LaunchpadUrl = "https://api.launchpad.net/1.0",
  [string]$DebianSnapshotUrl = "https://snapshot.debian.org",
  [string]$LauncherUrl = "https://github.com/AppImage/type2-runtime"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib/core.ps1")

# "pwsh -File" passes a list as one text with commas.
function Split-GpPathList {
  param([string[]]$Paths)

  foreach ($path in $Paths) {
    if ($path.Contains(",") -and -not (Test-Path -LiteralPath $path)) { $path.Split(",").Trim() | Where-Object { $_ } } else { $path }
  }
}
$Provenance = @(Split-GpPathList -Paths $Provenance)
$ToolchainSources = @(Split-GpPathList -Paths $ToolchainSources)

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

# A toolchain's SOURCES.json, with its files by hash and by build ID.
function Read-GpToolchainSources {
  param([string]$Path)

  $document = Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable
  if ($document["formatVersion"] -ne 1) { throw "$Path has formatVersion '$($document["formatVersion"])'; this script reads 1." }
  foreach ($key in @("release", "target", "archive")) {
    if ([string]$document[$key] -notmatch '^[A-Za-z0-9][A-Za-z0-9.+_-]*$') { throw "$Path has no usable '$key'." }
  }
  $archive = Join-Path (Split-Path -Parent (Resolve-Path -LiteralPath $Path).ProviderPath) $document["archive"]
  if (-not (Test-Path -LiteralPath $archive -PathType Leaf)) { throw "$Path needs its archive beside it: $archive" }
  $files = @{}
  foreach ($artifact in @($document["artifacts"])) {
    foreach ($file in @($artifact["files"])) {
      if ($file["sha256"]) { $files["sha256 " + ([string]$file["sha256"]).ToLowerInvariant()] = $file }
      if ($file["buildId"]) { $files["buildId " + ([string]$file["buildId"]).ToLowerInvariant()] = $file }
    }
  }
  return [pscustomobject]@{
    Name = "$($document["release"])-$($document["target"])"
    Document = $document
    Path = $Path
    Archive = $archive
    Files = $files
    # Input -> the packages' libraries built from it.
    Used = [ordered]@{}
  }
}

# Notes the inputs of a library that one of the toolchains built. $false when
# none did.
function Add-GpToolchainLibrary {
  param([object[]]$Toolchains, [System.Collections.IDictionary]$Library, [string]$File)

  foreach ($key in @("sha256", "buildId")) {
    if (-not $Library[$key]) { continue }
    foreach ($toolchain in $Toolchains) {
      $match = $toolchain.Files["$key " + ([string]$Library[$key]).ToLowerInvariant()]
      if ($null -eq $match) { continue }
      $inputs = @($match["inputs"] | Where-Object { $_ })
      if ($inputs.Count -eq 0) { continue }
      foreach ($name in $inputs) {
        if (-not $toolchain.Used.Contains($name)) { $toolchain.Used[$name] = [System.Collections.Generic.SortedSet[string]]::new() }
        $toolchain.Used[$name].Add($File) | Out-Null
      }
      return $true
    }
  }
  return $false
}

# Copies files out of a toolchain's source archive: path in it -> SHA-256.
function Copy-GpToolchainSourceFiles {
  param([string]$Archive, [hashtable]$Files, [string]$Destination)

  foreach ($path in $Files.Keys) {
    if ($path -notmatch '^[A-Za-z0-9][A-Za-z0-9.+~_-]*(/[A-Za-z0-9][A-Za-z0-9.+~_-]*)*$') { throw "unexpected path '$path'" }
  }
  $left = [System.Collections.Generic.HashSet[string]]::new([string[]]@($Files.Keys))
  $stream = [System.IO.File]::OpenRead($Archive)
  try {
    $reader = [System.Formats.Tar.TarReader]::new($stream)
    while ($left.Count -gt 0 -and $null -ne ($entry = $reader.GetNextEntry())) {
      # The archive has one folder at its top.
      $path = $entry.Name -replace '^(\./)?[^/]+/', ''
      if ($null -eq $entry.DataStream -or -not $left.Remove($path)) { continue }
      $target = Join-Path $Destination $path
      Ensure-GpDirectory -Path (Split-Path -Parent $target) | Out-Null
      $entry.ExtractToFile($target, $false)
      if ((Get-FileHash -Algorithm SHA256 -LiteralPath $target).Hash -ne $Files[$path]) { throw "$path doesn't match its hash" }
    }
  } finally {
    $stream.Dispose()
  }
  if ($left.Count -gt 0) { throw "$([System.IO.Path]::GetFileName($Archive)) has no $([string]::Join(', ', @($left | Sort-Object)))" }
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
  $toolchains = @($ToolchainSources | ForEach-Object { Read-GpToolchainSources -Path $_ })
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
      if ($toolchains.Count -gt 0 -and (Add-GpToolchainLibrary -Toolchains $toolchains -Library $library -File $file)) {
        continue
      }
      if (-not $package -and $library["origin"] -eq "toolchain") {
        $missing.Add("$file in $artifact`: the GNUstep toolchain built it. Its source archive, given with -ToolchainSources, has the source") | Out-Null
      } elseif (-not $package) {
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

  foreach ($toolchain in $toolchains) {
    if ($toolchain.Used.Count -eq 0) { continue }
    Write-Host "Source of GNUstep toolchain $($toolchain.Name) ($(@($toolchain.Used.Keys) -join ', '))"
    $folder = Ensure-GpDirectory -Path (Join-Path (Join-Path $tree "toolchain") $toolchain.Name)
    $lines = [System.Collections.Generic.List[string]]::new()
    try {
      # Each input with its patches, and the recipes that build them.
      $files = @{}
      foreach ($recipe in @($toolchain.Document["recipes"] | Where-Object { $_ })) { $files[[string]$recipe["path"]] = [string]$recipe["sha256"] }
      foreach ($name in $toolchain.Used.Keys) {
        $source = if ($toolchain.Document["inputs"] -is [System.Collections.IDictionary]) { $toolchain.Document["inputs"][$name] } else { $null }
        if ($null -eq $source) { throw "SOURCES.json has no input '$name'" }
        $files[[string]$source["path"]] = [string]$source["sha256"]
        $patches = @($source["patches"] | Where-Object { $_ })
        foreach ($patch in $patches) { $files[[string]$patch["path"]] = [string]$patch["sha256"] }
        $lines.Add("- $name $(if ($source["commit"]) { $source["commit"] } else { $source["version"] }) (toolchain $($toolchain.Name), $($patches.Count) patch(es)): $([string]::Join(', ', $toolchain.Used[$name]))") | Out-Null
      }
      Copy-GpToolchainSourceFiles -Archive $toolchain.Archive -Files $files -Destination $folder
      Copy-Item -LiteralPath $toolchain.Path -Destination (Join-Path $folder "SOURCES.json")
      $included.AddRange($lines)
    } catch {
      Remove-Item -Recurse -Force -LiteralPath $folder
      $all = @($toolchain.Used.Values | ForEach-Object { $_ } | Sort-Object -Unique)
      $missing.Add("$([string]::Join(', ', $all))`: the source archive of toolchain $($toolchain.Name) can't be used ($($_.Exception.Message))") | Out-Null
    }
  }

  $report = @("# Source code of the libraries in $([string]::Join(', ', $artifacts))", "")
  if ($included.Count -gt 0) { $report += @("Exactly the versions in those packages, as their distributions or the GNUstep toolchain publish them.", "") + $included.ToArray() }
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
