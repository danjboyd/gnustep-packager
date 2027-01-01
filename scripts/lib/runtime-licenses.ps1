# Ships the licence texts of the third-party runtime libraries in a package.
# The stage step copies those libraries from the build machine, so their
# licences are taken from the package that owns each one: on Windows from the
# package databases of MSYS2 and the GNUstep toolchain, on Debian and Ubuntu
# from dpkg. Dot-sourced by core.ps1.

# A package manager query's output lines. The exit code doesn't matter: dpkg -S
# fails when one of many patterns has no match.
function Invoke-GpPackageQuery {
  param(
    [Parameter(Mandatory = $true)]
    [string]$FilePath,
    [Parameter(Mandatory = $true)]
    [string[]]$ArgumentList
  )

  $previous = $env:LC_ALL
  try {
    $env:LC_ALL = "C"
    $result = Invoke-GpCapturedProcess -FilePath $FilePath -ArgumentList $ArgumentList
  } finally {
    $env:LC_ALL = $previous
  }
  return @(([string]$result.StdOut) -split "\r?\n" | Where-Object { $_ })
}

# Is the packaged library the installed one? A stripped or relinked ELF copy
# keeps its build ID.
function Test-GpSameLibrary {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Packaged,
    [Parameter(Mandatory = $true)]
    [string]$Installed
  )

  if (-not (Test-Path -LiteralPath $Installed -PathType Leaf)) {
    return $false
  }
  if ((Get-FileHash -Algorithm SHA256 -LiteralPath $Packaged).Hash -eq (Get-FileHash -Algorithm SHA256 -LiteralPath $Installed).Hash) {
    return $true
  }
  $buildId = Get-GpElfBuildId -Path $Packaged
  return (-not [string]::IsNullOrWhiteSpace($buildId)) -and $buildId -eq (Get-GpElfBuildId -Path $Installed)
}

# File name -> the files of that name, each with its package.
function Add-GpInstalledLibraryCandidate {
  param(
    [Parameter(Mandatory = $true)]
    [hashtable]$Candidates,
    [Parameter(Mandatory = $true)]
    [string]$Package,
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  $name = $Path.Substring($Path.LastIndexOf("/") + 1)
  if (-not $Candidates.ContainsKey($name)) {
    $Candidates[$name] = [System.Collections.Generic.List[psobject]]::new()
  }
  $Candidates[$name].Add([pscustomobject]@{ Package = $Package; Path = $Path }) | Out-Null
}

function Get-GpDpkgLibraryIndex {
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Names
  )

  $candidates = @{}
  foreach ($line in @(Invoke-GpPackageQuery -FilePath "dpkg" -ArgumentList (@("-S") + @($Names | ForEach-Object { "*/" + $_ })))) {
    # "libcairo2:amd64: /usr/lib/x86_64-linux-gnu/libcairo.so.2"; two owners
    # are separated by ", ". "diversion by ..." lines name no owner.
    if ($line -notmatch '^(?<owners>[a-z0-9][^/ ]*(, [^/ ]+)*): (?<path>/.+)$') {
      continue
    }
    $path = $Matches["path"]
    foreach ($owner in @($Matches["owners"] -split ", ")) {
      Add-GpInstalledLibraryCandidate -Candidates $candidates -Package $owner -Path $path
    }
  }
  return $candidates
}

# The sections of a pacman database file: "%NAME%", then its lines.
function Read-GpPacmanDatabaseFile {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  $sections = @{}
  $lines = $null
  foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
    if ($line -match '^%(?<section>[A-Z0-9]+)%$') {
      $lines = [System.Collections.Generic.List[string]]::new()
      $sections[$Matches["section"]] = $lines
    } elseif ($line -and $null -ne $lines) {
      $lines.Add($line) | Out-Null
    }
  }
  return $sections
}

# The SHA-256 of each DLL in a package that MSYS2's own build service made, from
# the package's "mtree" file; none for any other package. The database isn't
# updated when someone replaces a package's DLL, so a DLL is only MSYS2's build
# if its hash is here.
function Get-GpMsys2BuildHashes {
  param(
    [Parameter(Mandatory = $true)]
    [string]$PackageDirectory,
    [AllowEmptyString()]
    [string]$Packager
  )

  $mtreePath = Join-Path $PackageDirectory "mtree"
  # "CI (https://github.com/msys2/msys2-autobuild/...)", older ones without the site.
  if ($Packager -notmatch '^CI \((https://github\.com/)?msys2/msys2-autobuild/' -or -not (Test-Path -LiteralPath $mtreePath -PathType Leaf)) {
    return @()
  }
  $stream = [System.IO.File]::OpenRead($mtreePath)
  try {
    $reader = [System.IO.StreamReader]::new([System.IO.Compression.GZipStream]::new($stream, [System.IO.Compression.CompressionMode]::Decompress))
    $text = $reader.ReadToEnd()
  } finally {
    $stream.Dispose()
  }
  return @([regex]::Matches($text, '(?mi)^\S+\.dll .*\bsha256digest=([0-9a-f]{64})') | ForEach-Object { $_.Groups[1].Value.ToLowerInvariant() })
}

# The packages under Root that have one of these DLLs, from pacman's database
# there. MSYS2 has one, and so does gnustep-cli-new's Windows toolchain, which
# is made of MSYS2's packages.
function Get-GpPacmanLibraryIndex {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [Parameter(Mandatory = $true)]
    [string]$Origin,
    [Parameter(Mandatory = $true)]
    [string[]]$Names
  )

  $wanted = @{}
  foreach ($name in $Names) { $wanted[$name] = $true }
  $index = [pscustomobject]@{ Root = $Root; Origin = $Origin; Candidates = @{}; Licenses = @{}; Details = @{} }
  $database = Join-Path $Root "var/lib/pacman/local"
  if (-not (Test-Path -LiteralPath $database -PathType Container)) {
    return $index
  }

  foreach ($directory in @(Get-ChildItem -LiteralPath $database -Directory | Sort-Object -Property Name)) {
    $filesPath = Join-Path $directory.FullName "files"
    $descriptionPath = Join-Path $directory.FullName "desc"
    if (-not (Test-Path -LiteralPath $filesPath -PathType Leaf) -or -not (Test-Path -LiteralPath $descriptionPath -PathType Leaf)) {
      continue
    }
    # "clang64/bin/libcairo-2.dll"; a directory ends in "/".
    $files = @((Read-GpPacmanDatabaseFile -Path $filesPath)["FILES"] | Where-Object { $_ })
    $libraries = @($files | Where-Object { $_.EndsWith(".dll", [System.StringComparison]::OrdinalIgnoreCase) -and $wanted.ContainsKey($_.Substring($_.LastIndexOf("/") + 1)) })
    if ($libraries.Count -eq 0) {
      continue
    }
    $description = Read-GpPacmanDatabaseFile -Path $descriptionPath
    $package = [string]($description["NAME"] | Select-Object -First 1)
    foreach ($library in $libraries) {
      Add-GpInstalledLibraryCandidate -Candidates $index.Candidates -Package $package -Path $library
    }
    # Some packages keep theirs with the documentation, and ICU with its data.
    $index.Licenses[$package] = @($files | Where-Object { -not $_.EndsWith("/") -and ($_.Contains("/share/licenses/") -or $_ -match '/share/(doc|icu)/.+/(COPYING|LICEN[CS]E|COPYRIGHT)[^/]*$') })
    $index.Details[$package] = @{
      Version = [string]($description["VERSION"] | Select-Object -First 1)
      License = [string]::Join(", ", @($description["LICENSE"] | Where-Object { $_ } | ForEach-Object { $_ -replace "spdx:", "" }))
      Homepage = [string]($description["URL"] | Select-Object -First 1)
      # MSYS2 builds several packages from one source, under the source's name.
      SourcePackage = [string]($description["BASE"] | Select-Object -First 1)
      SourceVersion = [string]($description["VERSION"] | Select-Object -First 1)
      Msys2BuildHashes = @(Get-GpMsys2BuildHashes -PackageDirectory $directory.FullName -Packager ([string]($description["PACKAGER"] | Select-Object -First 1)))
    }
  }
  return $index
}

# The package a DLL came from, and where to read its licence texts. The DLL may
# be the installed one or the toolchain's copy, often of another version. For
# any other build, or if that package has no licence file, a package with a DLL
# of the same name, which carries the ABI version, is the best source there is.
function Find-GpMsys2LibraryOwner {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Packaged,
    [psobject[]]$Indexes = @()
  )

  $name = [System.IO.Path]::GetFileName($Packaged)
  $same = [System.Collections.Generic.List[psobject]]::new()
  $named = [System.Collections.Generic.List[psobject]]::new()
  foreach ($index in $Indexes) {
    if (-not $index.Candidates.ContainsKey($name)) {
      continue
    }
    foreach ($candidate in $index.Candidates[$name]) {
      $isSame = Test-GpSameLibrary -Packaged $Packaged -Installed (Join-Path $index.Root $candidate.Path)
      $owner = [pscustomobject]@{
        Package = $candidate.Package
        Origin = $(if ($isSame) { $index.Origin } else { "name" })
        Detail = $index.Details[$candidate.Package]
        Files = @($index.Licenses[$candidate.Package] | Where-Object { $_ } | ForEach-Object { Join-Path $index.Root $_ } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
      }
      if ($isSame) { $same.Add($owner) | Out-Null } else { $named.Add($owner) | Out-Null }
    }
  }
  $owners = @($same.ToArray()) + @($named.ToArray())
  return @($owners | Where-Object { $_.Files.Count -gt 0 }) + $owners | Select-Object -First 1
}

# Package -> version, licence, homepage and source package, from dpkg.
function Get-GpInstalledPackageDetails {
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Packages
  )

  # dpkg doesn't record a licence name; the copyright file has it.
  $details = @{}
  foreach ($line in @(Invoke-GpPackageQuery -FilePath "dpkg-query" -ArgumentList (@("-W", "-f", '${binary:Package}|${Version}|${Homepage}|${source:Package}|${source:Version}\n') + $Packages))) {
    $fields = @($line -split "\|", 5)
    if ($fields.Count -eq 5) {
      $details[$fields[0]] = @{ Version = $fields[1]; License = $null; Homepage = $fields[2]; SourcePackage = $fields[3]; SourceVersion = $fields[4] }
    }
  }
  return $details
}

# What the provenance file says about a library: enough to find the exact
# source it was built from. A package that only has a file of the same name
# isn't where the library came from, so it isn't named.
function Get-GpRuntimeLibraryRecord {
  param(
    [Parameter(Mandatory = $true)]
    [string]$PackageRoot,
    [Parameter(Mandatory = $true)]
    [System.IO.FileInfo]$File,
    [AllowNull()]
    [psobject]$Owner,
    [hashtable]$Details = @{}
  )

  $detail = $null
  $isKnown = $null -ne $Owner -and $Owner.Origin -ne "name"
  if ($isKnown) {
    $detail = if ($null -ne $Owner.Detail) { $Owner.Detail } elseif ($Details.ContainsKey($Owner.Package)) { $Details[$Owner.Package] } else { $Details[($Owner.Package -replace ':.*$', '')] }
  }
  $buildId = Get-GpElfBuildId -Path $File.FullName
  $sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $File.FullName).Hash.ToLowerInvariant()
  return [ordered]@{
    path = [System.IO.Path]::GetRelativePath($PackageRoot, $File.FullName) -replace "\\", "/"
    sha256 = $sha256
    buildId = $(if ([string]::IsNullOrWhiteSpace($buildId)) { $null } else { $buildId })
    # "installed" on the build machine, or from the GNUstep "toolchain".
    origin = $(if ($isKnown) { $Owner.Origin } else { $null })
    package = $(if ($isKnown) { $Owner.Package -replace ':.*$', '' } else { $null })
    version = $(if ($null -ne $detail) { $detail.Version } else { $null })
    sourcePackage = $(if ($null -ne $detail -and $detail.SourcePackage) { $detail.SourcePackage } else { $null })
    sourceVersion = $(if ($null -ne $detail -and $detail.SourcePackage) { $detail.SourceVersion } else { $null })
    # Unchanged from MSYS2's own build, so MSYS2's source of that version is
    # its source. Null outside MSYS2.
    msys2Build = $(if ($null -ne $detail -and $detail.ContainsKey("Msys2BuildHashes")) { $detail["Msys2BuildHashes"] -contains $sha256 } else { $null })
  }
}

# The libraries gnustep-cli-new's Linux toolchains build themselves, and the
# project each is from. No package manager knows them. The back end is a bundle
# without an ending.
$script:GpLinuxToolchainLibraries = [ordered]@{
  '^libobjc\.so' = @{ Project = "libobjc2"; License = "MIT"; Homepage = "https://github.com/gnustep/libobjc2" }
  '^lib(dispatch|BlocksRuntime)\.so' = @{ Project = "libdispatch"; License = "Apache-2.0 WITH Swift-exception"; Homepage = "https://github.com/swiftlang/swift-corelibs-libdispatch" }
  '^libgnustep-base\.so' = @{ Project = "libs-base"; License = "LGPL-2.1-or-later"; Homepage = "https://github.com/gnustep/libs-base" }
  '^libgnustep-corebase\.so' = @{ Project = "libs-corebase"; License = "LGPL-2.1-or-later"; Homepage = "https://github.com/gnustep/libs-corebase" }
  '^libgnustep-gui\.so' = @{ Project = "libs-gui"; License = "LGPL-2.1-or-later"; Homepage = "https://github.com/gnustep/libs-gui" }
  '^libgnustep-back-[0-9]+$' = @{ Project = "libs-back"; License = "LGPL-2.1-or-later"; Homepage = "https://github.com/gnustep/libs-back" }
}

# The project a library is from, if it's the Linux toolchain's own copy. The
# licence texts are the toolchain's (share/licenses/<project>) or, as it has
# none so far, those in this repository (licenses/gnustep).
function Find-GpLinuxToolchainLibraryOwner {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Packaged,
    # File name -> its paths in the toolchain.
    [hashtable]$ToolchainFiles = @{},
    [hashtable]$Commits = @{},
    [string]$ToolchainRoot,
    [string]$SuppliedRoot = (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) "licenses/gnustep")
  )

  $name = [System.IO.Path]::GetFileName($Packaged)
  $pattern = @($script:GpLinuxToolchainLibraries.Keys | Where-Object { $name -cmatch $_ }) | Select-Object -First 1
  if ($null -eq $pattern) {
    return $null
  }
  $known = $script:GpLinuxToolchainLibraries[$pattern]
  # A stage may have the file under the name of a link to it, or the reverse.
  $candidates = @($ToolchainFiles.Keys | Where-Object { $_ -cmatch $pattern } | ForEach-Object { $ToolchainFiles[$_] })
  if (@($candidates | Where-Object { Test-GpSameLibrary -Packaged $Packaged -Installed $_ }).Count -eq 0) {
    return $null
  }
  $directory = Join-Path $ToolchainRoot "share/licenses/$($known.Project)"
  $files = @(Get-ChildItem -LiteralPath $directory -File -ErrorAction SilentlyContinue | Sort-Object -Property Name | ForEach-Object { $_.FullName })
  $supplied = $null
  if ($files.Count -eq 0) {
    $files = @(Get-ChildItem -LiteralPath (Join-Path $SuppliedRoot $known.Project) -File | Sort-Object -Property Name | ForEach-Object { $_.FullName })
    $supplied = [string](Get-Content -Raw -LiteralPath (Join-Path $SuppliedRoot "versions.json") | ConvertFrom-Json -AsHashtable)[$known.Project]
  }
  return [pscustomobject]@{
    Package = $known.Project
    Origin = "toolchain"
    Detail = @{ Version = $Commits[$known.Project]; License = $known.License; Homepage = $known.Homepage; SourcePackage = $null; SourceVersion = $null }
    Files = $files
    SuppliedVersion = $supplied
  }
}

# The toolchain's files that Find-GpLinuxToolchainLibraryOwner looks at, and the
# commit of each project, which is in the toolchain's source-lock.json.
function Get-GpLinuxToolchainLibraryIndex {
  param(
    [string]$Root
  )

  $index = [pscustomobject]@{ Files = @{}; Commits = @{} }
  if ([string]::IsNullOrWhiteSpace($Root)) {
    return $index
  }
  $lockPath = Join-Path $Root "source-lock.json"
  if (-not (Test-Path -LiteralPath $lockPath -PathType Leaf)) {
    return $index
  }
  foreach ($component in @((Get-Content -Raw -LiteralPath $lockPath | ConvertFrom-Json -AsHashtable)["components"])) {
    $index.Commits[[string]$component["name"]] = [string]$component["revision"]
  }
  foreach ($file in @(Get-ChildItem -LiteralPath $Root -Recurse -File -Filter "lib*")) {
    if (@($script:GpLinuxToolchainLibraries.Keys | Where-Object { $file.Name -cmatch $_ }).Count -gt 0) {
      if (-not $index.Files.ContainsKey($file.Name)) { $index.Files[$file.Name] = [System.Collections.Generic.List[string]]::new() }
      $index.Files[$file.Name].Add($file.FullName) | Out-Null
    }
  }
  return $index
}

# "libobjc" for libobjc.so.4.6, "zlib1" for zlib1.dll.
function Get-GpLibraryBaseName {
  param(
    [string]$Name
  )

  return ($Name -replace '\.(dll|so(\.[0-9.]+)?)$', '')
}

# Without the libraries a notice covers.
function Select-GpUncoveredLibraryNames {
  param(
    [string[]]$Names = @(),
    [Parameter(Mandatory = $true)]
    [hashtable]$Declared
  )

  return @($Names | Where-Object { -not $Declared.ContainsKey((Get-GpLibraryBaseName -Name $_)) } | Sort-Object -Unique)
}

# Copies the licence texts of the libraries in PackageRoot to
# <LicenseDirectory>/runtime/<package>/. Returns the notice entries, the
# libraries no package has (Missing), those whose package has no licence file
# (WithoutText), and for the provenance file every library with the package it
# is from (Libraries).
# The licence texts this repository has for an MSYS2 package that ships none
# (licenses/msys2), and the version of the project they are from. $null when
# there are none.
function Get-GpSuppliedMsys2Licenses {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Package,
    [string]$Root = (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) "licenses/msys2")
  )

  $name = $Package -replace '^mingw-w64-(?:(?:clang|ucrt)-)?(?:x86_64|aarch64|i686)-', ''
  $directory = Join-Path $Root $name
  if ($name -eq $Package -or -not (Test-Path -LiteralPath $directory -PathType Container)) {
    return $null
  }
  $versions = Get-Content -Raw -LiteralPath (Join-Path $Root "versions.json") | ConvertFrom-Json -AsHashtable
  return [pscustomobject]@{
    Files = [string[]]@(Get-ChildItem -LiteralPath $directory -File | Sort-Object -Property Name | ForEach-Object { $_.FullName })
    Version = [string]$versions[$name]
  }
}

function Copy-GpRuntimeLibraryLicenses {
  param(
    [Parameter(Mandatory = $true)]
    [string]$PackageRoot,
    # Relative to PackageRoot, as the notice report shows it.
    [Parameter(Mandatory = $true)]
    [string]$LicenseDirectory,
    [Parameter(Mandatory = $true)]
    [ValidateSet("windows", "linux")]
    [string]$Platform,
    # The manifest's own notices. One covers the libraries it lists, and a
    # library named like it or its file.
    [object[]]$DeclaredEntries = @(),
    [string]$ToolchainRoot = $env:GP_GNUSTEP_CLI_ROOT,
    [string]$DocumentationRoot = "/usr/share/doc",
    [string]$CommonLicenseRoot = "/usr/share/common-licenses"
  )

  $pattern = if ($Platform -eq "windows") { '\.dll$' } else { '\.so(\.[0-9.]+)?$|^libgnustep-back-[0-9]+$' }
  $libraries = @(Get-ChildItem -LiteralPath $PackageRoot -Recurse -File -Force |
    Where-Object { $_.Name -match $pattern -and -not ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) } |
    Sort-Object -Property FullName)
  $none = [pscustomobject]@{ Entries = @(); Missing = @(); WithoutText = @(); Libraries = @() }
  if ($libraries.Count -eq 0) {
    return $none
  }

  $names = [string[]]@($libraries | ForEach-Object { $_.Name } | Sort-Object -Unique)
  $pacmanIndexes = @()
  $dpkgCandidates = @{}
  $toolchainIndex = $null
  if ($Platform -eq "linux") {
    $toolchainIndex = Get-GpLinuxToolchainLibraryIndex -Root $ToolchainRoot
  }
  if ($Platform -eq "windows") {
    $pacmanPath = Get-GpMsys2PacmanPath
    $pacmanIndexes = @(
      if (-not [string]::IsNullOrWhiteSpace($pacmanPath)) {
        # <root>/usr/bin/pacman.exe
        Get-GpPacmanLibraryIndex -Root (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $pacmanPath))) -Origin "installed" -Names $names
      }
      if (-not [string]::IsNullOrWhiteSpace($ToolchainRoot)) {
        Get-GpPacmanLibraryIndex -Root $ToolchainRoot -Origin "toolchain" -Names $names
      }
    )
  } elseif ($null -ne (Get-Command dpkg -ErrorAction SilentlyContinue)) {
    $dpkgCandidates = Get-GpDpkgLibraryIndex -Names $names
  }

  $declared = @{}
  foreach ($entry in $DeclaredEntries) {
    foreach ($name in @([string]$entry.Name) + @($entry.Libraries)) {
      $declared[(Get-GpLibraryBaseName -Name $name)] = $true
    }
    if (-not [string]::IsNullOrWhiteSpace($entry.StageRelativePath)) {
      $declared[(Get-GpLibraryBaseName -Name ([System.IO.Path]::GetFileNameWithoutExtension([string]$entry.StageRelativePath)))] = $true
    }
  }

  # Package -> its libraries here, and where its licence texts come from.
  $owned = [ordered]@{}
  $missing = [System.Collections.Generic.List[string]]::new()
  $found = [System.Collections.Generic.List[psobject]]::new()
  foreach ($library in $libraries) {
    $owner = $null
    if ($Platform -eq "windows") {
      $owner = Find-GpMsys2LibraryOwner -Packaged $library.FullName -Indexes $pacmanIndexes
    } elseif ($dpkgCandidates.ContainsKey($library.Name)) {
      $same = @($dpkgCandidates[$library.Name] | Where-Object { Test-GpSameLibrary -Packaged $library.FullName -Installed $_.Path } | Select-Object -First 1)
      if ($same.Count -gt 0) {
        # Debian's names carry the architecture: libcairo2:amd64.
        $copyright = Join-Path (Join-Path $DocumentationRoot ($same[0].Package -replace ':.*$', '')) "copyright"
        $owner = [pscustomobject]@{ Package = $same[0].Package; Origin = "installed"; Detail = $null; Files = @($copyright | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }) }
      }
    }
    if ($null -eq $owner -and $Platform -eq "linux") {
      $owner = Find-GpLinuxToolchainLibraryOwner -Packaged $library.FullName -ToolchainFiles $toolchainIndex.Files -Commits $toolchainIndex.Commits -ToolchainRoot $ToolchainRoot
    }
    $found.Add([pscustomobject]@{ File = $library; Owner = $owner }) | Out-Null
    if ($null -eq $owner) {
      $missing.Add($library.Name) | Out-Null
      continue
    }
    if ($Platform -eq "windows" -and @($owner.Files).Count -eq 0) {
      $supplied = Get-GpSuppliedMsys2Licenses -Package $owner.Package
      if ($null -ne $supplied) {
        $owner = [pscustomobject]@{ Package = $owner.Package; Origin = $owner.Origin; Detail = $owner.Detail; Files = $supplied.Files; SuppliedVersion = $supplied.Version }
      }
    }
    if (-not $owned.Contains($owner.Package)) {
      $owned[$owner.Package] = [pscustomobject]@{ Libraries = [System.Collections.Generic.List[string]]::new(); Origin = $owner.Origin; Detail = $owner.Detail; Files = $owner.Files; SuppliedVersion = $(if ($owner.PSObject.Properties["SuppliedVersion"]) { $owner.SuppliedVersion } else { $null }) }
    }
    $owned[$owner.Package].Libraries.Add($library.Name) | Out-Null
  }

  $details = @{}
  $dpkgPackages = [string[]]@($owned.Keys | Where-Object { $null -eq $owned[$_].Detail })
  if ($Platform -eq "linux" -and $dpkgPackages.Count -gt 0) {
    $details = Get-GpInstalledPackageDetails -Packages $dpkgPackages
  }
  $records = @($found | ForEach-Object { Get-GpRuntimeLibraryRecord -PackageRoot $PackageRoot -File $_.File -Owner $_.Owner -Details $details })
  if ($owned.Count -eq 0) {
    return [pscustomobject]@{ Entries = @(); Missing = [string[]]@(Select-GpUncoveredLibraryNames -Names $missing.ToArray() -Declared $declared); WithoutText = @(); Libraries = $records }
  }

  $runtimeRelative = $LicenseDirectory.Trim("/") + "/runtime"
  $entries = [System.Collections.Generic.List[psobject]]::new()
  $common = @{}
  $withoutText = [System.Collections.Generic.List[string]]::new()
  foreach ($package in @($owned.Keys | Sort-Object)) {
    $plainName = $package -replace ':.*$', ''
    $files = @($owned[$package].Files)
    if ($files.Count -eq 0) {
      foreach ($name in $owned[$package].Libraries) { $withoutText.Add($name) | Out-Null }
      continue
    }

    $relative = "$runtimeRelative/$plainName"
    $target = Ensure-GpDirectory -Path (Join-Path $PackageRoot $relative)
    foreach ($file in $files) {
      # Keep the folders below <name>/: two can hold a COPYING.
      $below = [System.IO.Path]::GetFileName($file)
      if (($file -replace "\\", "/") -match '/share/(licenses|doc|icu)/[^/]+/(?<below>.+)$') {
        $below = $Matches["below"]
      }
      $destination = Join-Path $target $below
      Ensure-GpDirectory -Path (Split-Path -Parent $destination) | Out-Null
      [System.IO.File]::WriteAllBytes($destination, [System.IO.File]::ReadAllBytes($file))
      if ($Platform -eq "linux") {
        # A Debian copyright file refers to the long texts instead of repeating them.
        foreach ($match in [regex]::Matches([System.IO.File]::ReadAllText($file), '/usr/share/common-licenses/(?<name>[A-Za-z0-9.+-]*[A-Za-z0-9+])')) {
          $common[$match.Groups["name"].Value] = $true
        }
      }
    }

    $detail = if ($null -ne $owned[$package].Detail) { $owned[$package].Detail } elseif ($details.ContainsKey($package)) { $details[$package] } elseif ($details.ContainsKey($plainName)) { $details[$plainName] } else { @{ Version = $null; License = $null; Homepage = $null } }
    $provided = [string]::Join(", ", @($owned[$package].Libraries | Sort-Object -Unique))
    $source = switch ($owned[$package].Origin) {
      "installed" { "Installed package that provided $provided" }
      "toolchain" { "GNUstep toolchain, which provided $provided and these licence texts" }
      default { "Provides $provided. The licence texts are from version $($detail.Version), which may differ from the bundled one" }
    }
    if ($null -ne $owned[$package].SuppliedVersion) {
      $source = if ($Platform -eq "windows") {
        "Provides $provided. MSYS2's package has no licence texts; these are from the project's $($owned[$package].SuppliedVersion) source release"
      } else {
        "GNUstep toolchain, which provided $provided. It has no licence texts; these are from the project's commit $($owned[$package].SuppliedVersion)"
      }
    }
    $entries.Add([pscustomobject]@{
      Name = $plainName
      Version = $(if ($owned[$package].Origin -ne "name") { $detail.Version } else { $null })
      License = $detail.License
      Source = $source
      Homepage = $detail.Homepage
      StageRelativePath = $relative
      InstalledPath = $target
    }) | Out-Null
  }

  foreach ($name in @($common.Keys | Sort-Object)) {
    $commonPath = Join-Path $CommonLicenseRoot $name
    if (Test-Path -LiteralPath $commonPath -PathType Leaf) {
      $target = Ensure-GpDirectory -Path (Join-Path $PackageRoot "$runtimeRelative/common-licenses")
      [System.IO.File]::WriteAllBytes((Join-Path $target $name), [System.IO.File]::ReadAllBytes($commonPath))
    }
  }

  return [pscustomobject]@{
    Entries = @($entries.ToArray())
    Missing = [string[]]@(Select-GpUncoveredLibraryNames -Names $missing.ToArray() -Declared $declared)
    WithoutText = [string[]]@(Select-GpUncoveredLibraryNames -Names $withoutText.ToArray() -Declared $declared)
    Libraries = $records
  }
}

function Get-GpMissingLicenseWarning {
  param(
    [string[]]$Missing = @(),
    [string[]]$WithoutText = @()
  )

  $count = @($Missing).Count + @($WithoutText).Count
  if ($count -eq 0) {
    return $null
  }
  $reasons = @(
    if (@($Missing).Count -gt 0) { "No package was found for: {0}." -f [string]::Join(", ", $Missing) }
    if (@($WithoutText).Count -gt 0) { "The package has no licence file: {0}." -f [string]::Join(", ", $WithoutText) }
  )
  return ("No licence text was found for {0} runtime librar{1} in this package. {2} Unless your own notices cover them, stage their licence files and list them in compliance.runtimeNotices." -f $count, $(if ($count -eq 1) { "y" } else { "ies" }), [string]::Join(" ", $reasons))
}

# Warns about the libraries without a licence text, or throws when the manifest
# sets compliance.requireLicenseTexts. Returns the log line, or $null when every
# library has its text.
function Assert-GpRuntimeLicenseTexts {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest,
    [Parameter(Mandatory = $true)]
    [psobject]$Licenses
  )

  $message = Get-GpMissingLicenseWarning -Missing $Licenses.Missing -WithoutText $Licenses.WithoutText
  if ($null -eq $message) {
    return $null
  }
  $compliance = $Manifest["compliance"]
  if ($compliance -is [System.Collections.IDictionary] -and $compliance["requireLicenseTexts"] -eq $true) {
    throw ("{0} The build stops because compliance.requireLicenseTexts is true." -f $message)
  }
  Write-Warning $message -WarningAction Continue
  return ("WARNING: " + $message)
}
