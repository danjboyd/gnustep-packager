# Ships the licence texts of the third-party runtime libraries in a package.
# The stage step copies those libraries from the build machine, so their
# licences are taken from the installed package that owns each one: pacman's
# on Windows (MSYS2), dpkg's on Debian and Ubuntu. Dot-sourced by core.ps1.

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

# File name -> the installed files of that name, each with its package.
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
  return [pscustomobject]@{ Root = ""; Candidates = $candidates; Licenses = @{} }
}

function Get-GpPacmanLibraryIndex {
  param(
    [Parameter(Mandatory = $true)]
    [string]$PacmanPath,
    [Parameter(Mandatory = $true)]
    [string[]]$Names
  )

  # <root>/usr/bin/pacman.exe
  $root = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PacmanPath))
  $wanted = @{}
  foreach ($name in $Names) { $wanted[$name] = $true }
  $candidates = @{}
  $licenses = @{}
  foreach ($line in @(Invoke-GpPackageQuery -FilePath $PacmanPath -ArgumentList @("-Ql"))) {
    # "mingw-w64-clang-x86_64-cairo /clang64/bin/libcairo-2.dll"
    $space = $line.IndexOf(" ")
    if ($space -lt 1 -or $line.EndsWith("/")) {
      continue
    }
    $path = $line.Substring($space + 1)
    if ($path.EndsWith(".dll", [System.StringComparison]::OrdinalIgnoreCase)) {
      if ($wanted.ContainsKey($path.Substring($path.LastIndexOf("/") + 1))) {
        Add-GpInstalledLibraryCandidate -Candidates $candidates -Package $line.Substring(0, $space) -Path $path
      }
    } elseif ($path.Contains("/share/licenses/") -or $path -match '/share/doc/.+/(COPYING|LICEN[CS]E|COPYRIGHT)[^/]*$') {
      # Some packages keep theirs with the documentation.
      $package = $line.Substring(0, $space)
      if (-not $licenses.ContainsKey($package)) {
        $licenses[$package] = [System.Collections.Generic.List[string]]::new()
      }
      $licenses[$package].Add($path) | Out-Null
    }
  }
  return [pscustomobject]@{ Root = $root; Candidates = $candidates; Licenses = $licenses }
}

# The package a DLL came from, and where to read its licence texts. The DLL may
# be the installed one, or the copy in a toolchain such as gnustep-cli-new's:
# that has MSYS2's packages, often in other versions than the installed ones,
# but no package database. Its own licence files are the right ones then. For
# any other build, the installed package that has a DLL of the same name, which
# carries the ABI version, is the best source there is.
function Find-GpMsys2LibraryOwner {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Packaged,
    [Parameter(Mandatory = $true)]
    [psobject[]]$Candidates,
    [Parameter(Mandatory = $true)]
    [psobject]$Index,
    [string]$ToolchainRoot
  )

  foreach ($candidate in $Candidates) {
    if (Test-GpSameLibrary -Packaged $Packaged -Installed (Join-Path $Index.Root $candidate.Path.TrimStart("/"))) {
      return [pscustomobject]@{ Package = $candidate.Package; Root = $Index.Root; Origin = "installed" }
    }
  }
  if (-not [string]::IsNullOrWhiteSpace($ToolchainRoot)) {
    foreach ($candidate in $Candidates) {
      if (Test-GpSameLibrary -Packaged $Packaged -Installed (Join-Path $ToolchainRoot $candidate.Path.TrimStart("/"))) {
        $texts = @(if ($Index.Licenses.ContainsKey($candidate.Package)) { $Index.Licenses[$candidate.Package] })
        if (@($texts | Where-Object { Test-Path -LiteralPath (Join-Path $ToolchainRoot $_.TrimStart("/")) -PathType Leaf }).Count -gt 0) {
          return [pscustomobject]@{ Package = $candidate.Package; Root = $ToolchainRoot; Origin = "toolchain" }
        }
      }
    }
  }
  return [pscustomobject]@{ Package = $Candidates[0].Package; Root = $Index.Root; Origin = "name" }
}

# Package -> version, licence and homepage.
function Get-GpInstalledPackageDetails {
  param(
    [string]$PacmanPath,
    [Parameter(Mandatory = $true)]
    [string[]]$Packages
  )

  $details = @{}
  if (-not [string]::IsNullOrWhiteSpace($PacmanPath)) {
    $current = $null
    foreach ($line in @(Invoke-GpPackageQuery -FilePath $PacmanPath -ArgumentList (@("-Qi", "--") + $Packages))) {
      if ($line -notmatch '^(?<field>[A-Z][A-Za-z ]*?)\s*: (?<value>.*)$') {
        continue
      }
      $value = $Matches["value"].Trim()
      switch ($Matches["field"]) {
        "Name" { $current = @{ Version = $null; License = $null; Homepage = $null }; $details[$value] = $current }
        "Version" { if ($current) { $current.Version = $value } }
        "Licenses" { if ($current) { $current.License = ($value -replace "spdx:", "") -replace "\s{2,}", ", " } }
        "URL" { if ($current) { $current.Homepage = $value } }
      }
    }
    return $details
  }

  # dpkg doesn't record a licence name; the copyright file has it.
  foreach ($line in @(Invoke-GpPackageQuery -FilePath "dpkg-query" -ArgumentList (@("-W", "-f", '${binary:Package}|${Version}|${Homepage}\n') + $Packages))) {
    $fields = @($line -split "\|", 3)
    if ($fields.Count -eq 3) {
      $details[$fields[0]] = @{ Version = $fields[1]; License = $null; Homepage = $fields[2] }
    }
  }
  return $details
}

function Select-GpUncoveredLibraryNames {
  param(
    [string[]]$Names = @(),
    [Parameter(Mandatory = $true)]
    [hashtable]$Declared
  )

  return @($Names | Where-Object { -not $Declared.ContainsKey([System.IO.Path]::GetFileNameWithoutExtension($_)) } | Sort-Object -Unique)
}

# Copies the licence texts of the libraries in PackageRoot to
# <LicenseDirectory>/runtime/<package>/. Returns the notice entries, the
# libraries no installed package has (Missing), and those whose package has no
# licence file (WithoutText).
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
    # The manifest's own notices: a library named like one is covered by it.
    [object[]]$DeclaredEntries = @(),
    [string]$ToolchainRoot = $env:GP_GNUSTEP_CLI_ROOT,
    [string]$DocumentationRoot = "/usr/share/doc",
    [string]$CommonLicenseRoot = "/usr/share/common-licenses"
  )

  $pattern = if ($Platform -eq "windows") { '\.dll$' } else { '\.so(\.[0-9.]+)?$' }
  $libraries = @(Get-ChildItem -LiteralPath $PackageRoot -Recurse -File -Force |
    Where-Object { $_.Name -match $pattern -and -not ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) } |
    Sort-Object -Property FullName)
  $none = [pscustomobject]@{ Entries = @(); Missing = @(); WithoutText = @() }
  if ($libraries.Count -eq 0) {
    return $none
  }

  $names = [string[]]@($libraries | ForEach-Object { $_.Name } | Sort-Object -Unique)
  $pacmanPath = $null
  $index = [pscustomobject]@{ Root = ""; Candidates = @{}; Licenses = @{} }
  if ($Platform -eq "windows") {
    $pacmanPath = Get-GpMsys2PacmanPath
    if (-not [string]::IsNullOrWhiteSpace($pacmanPath)) {
      $index = Get-GpPacmanLibraryIndex -PacmanPath $pacmanPath -Names $names
    }
  } elseif ($null -ne (Get-Command dpkg -ErrorAction SilentlyContinue)) {
    $index = Get-GpDpkgLibraryIndex -Names $names
  }

  $declared = @{}
  foreach ($entry in $DeclaredEntries) {
    $declared[[string]$entry.Name] = $true
    if (-not [string]::IsNullOrWhiteSpace($entry.StageRelativePath)) {
      $declared[[System.IO.Path]::GetFileNameWithoutExtension([string]$entry.StageRelativePath)] = $true
    }
  }

  # Package -> its libraries here, and where its licence texts come from.
  $owned = [ordered]@{}
  $missing = [System.Collections.Generic.List[string]]::new()
  foreach ($library in $libraries) {
    $owner = $null
    if ($index.Candidates.ContainsKey($library.Name)) {
      $named = [psobject[]]@($index.Candidates[$library.Name])
      if ($Platform -eq "windows") {
        $owner = Find-GpMsys2LibraryOwner -Packaged $library.FullName -Candidates $named -Index $index -ToolchainRoot $ToolchainRoot
      } else {
        $same = @($named | Where-Object { Test-GpSameLibrary -Packaged $library.FullName -Installed $_.Path } | Select-Object -First 1)
        if ($same.Count -gt 0) {
          $owner = [pscustomobject]@{ Package = $same[0].Package; Root = ""; Origin = "installed" }
        }
      }
    }
    if ($null -eq $owner) {
      $missing.Add($library.Name) | Out-Null
      continue
    }
    if (-not $owned.Contains($owner.Package)) {
      $owned[$owner.Package] = [pscustomobject]@{ Libraries = [System.Collections.Generic.List[string]]::new(); Root = $owner.Root; Origin = $owner.Origin }
    }
    $owned[$owner.Package].Libraries.Add($library.Name) | Out-Null
  }
  if ($owned.Count -eq 0) {
    return [pscustomobject]@{ Entries = @(); Missing = [string[]]@(Select-GpUncoveredLibraryNames -Names $missing.ToArray() -Declared $declared); WithoutText = @() }
  }

  $details = Get-GpInstalledPackageDetails -PacmanPath $pacmanPath -Packages ([string[]]@($owned.Keys))
  $runtimeRelative = $LicenseDirectory.Trim("/") + "/runtime"
  $entries = [System.Collections.Generic.List[psobject]]::new()
  $common = @{}
  $withoutText = [System.Collections.Generic.List[string]]::new()
  foreach ($package in @($owned.Keys | Sort-Object)) {
    # Debian's names carry the architecture: libcairo2:amd64.
    $plainName = $package -replace ':.*$', ''
    if ($Platform -eq "windows") {
      $files = @(if ($index.Licenses.ContainsKey($package)) { $index.Licenses[$package] | ForEach-Object { Join-Path $owned[$package].Root $_.TrimStart("/") } })
    } else {
      $files = @(Join-Path (Join-Path $DocumentationRoot $plainName) "copyright")
    }
    $files = @($files | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
    if ($files.Count -eq 0) {
      foreach ($name in $owned[$package].Libraries) { $withoutText.Add($name) | Out-Null }
      continue
    }

    $relative = "$runtimeRelative/$plainName"
    $target = Ensure-GpDirectory -Path (Join-Path $PackageRoot $relative)
    foreach ($file in $files) {
      # Keep the folders below <name>/: two can hold a COPYING.
      $below = [System.IO.Path]::GetFileName($file)
      if (($file -replace "\\", "/") -match '/share/(licenses|doc)/[^/]+/(?<below>.+)$') {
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

    $detail = if ($details.ContainsKey($package)) { $details[$package] } elseif ($details.ContainsKey($plainName)) { $details[$plainName] } else { @{ Version = $null; License = $null; Homepage = $null } }
    $provided = [string]::Join(", ", @($owned[$package].Libraries | Sort-Object -Unique))
    $source = switch ($owned[$package].Origin) {
      "installed" { "Installed package that provided $provided" }
      "toolchain" { "GNUstep toolchain, which provided $provided and these licence texts" }
      default { "Provides $provided. The licence texts are from the installed version $($detail.Version), which may differ from the bundled one" }
    }
    $entries.Add([pscustomobject]@{
      Name = $plainName
      Version = $(if ($owned[$package].Origin -eq "installed") { $detail.Version } else { $null })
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
    if (@($Missing).Count -gt 0) { "Not found in an installed package: {0}." -f [string]::Join(", ", $Missing) }
    if (@($WithoutText).Count -gt 0) { "The installed package has no licence file: {0}." -f [string]::Join(", ", $WithoutText) }
  )
  return ("No licence text was found for {0} runtime librar{1} in this package. {2} Unless your own notices cover them, stage their licence files and list them in compliance.runtimeNotices." -f $count, $(if ($count -eq 1) { "y" } else { "ies" }), [string]::Join(" ", $reasons))
}
