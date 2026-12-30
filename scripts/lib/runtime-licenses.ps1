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

  # Either separator: Join-Path writes "\" on Windows.
  $name = [System.IO.Path]::GetFileName($Path)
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
  return [pscustomobject]@{ Candidates = $candidates; Licenses = $null }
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
        Add-GpInstalledLibraryCandidate -Candidates $candidates -Package $line.Substring(0, $space) -Path (Join-Path $root $path.TrimStart("/"))
      }
    } elseif ($path.Contains("/share/licenses/") -or $path -match '/share/doc/.+/(COPYING|LICEN[CS]E|COPYRIGHT)[^/]*$') {
      # Some packages keep theirs with the documentation.
      $package = $line.Substring(0, $space)
      if (-not $licenses.ContainsKey($package)) {
        $licenses[$package] = [System.Collections.Generic.List[string]]::new()
      }
      $licenses[$package].Add((Join-Path $root $path.TrimStart("/"))) | Out-Null
    }
  }
  return [pscustomobject]@{ Candidates = $candidates; Licenses = $licenses }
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

# Copies the licence texts of the libraries in PackageRoot to
# <LicenseDirectory>/runtime/<package>/. Returns the notice entries, and the
# libraries whose package or licence text wasn't found.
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
    [string]$DocumentationRoot = "/usr/share/doc",
    [string]$CommonLicenseRoot = "/usr/share/common-licenses"
  )

  $pattern = if ($Platform -eq "windows") { '\.dll$' } else { '\.so(\.[0-9.]+)?$' }
  $libraries = @(Get-ChildItem -LiteralPath $PackageRoot -Recurse -File -Force |
    Where-Object { $_.Name -match $pattern -and -not ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) } |
    Sort-Object -Property FullName)
  $none = [pscustomobject]@{ Entries = @(); Missing = @() }
  if ($libraries.Count -eq 0) {
    return $none
  }

  $names = [string[]]@($libraries | ForEach-Object { $_.Name } | Sort-Object -Unique)
  $pacmanPath = $null
  $index = [pscustomobject]@{ Candidates = @{}; Licenses = @{} }
  if ($Platform -eq "windows") {
    $pacmanPath = Get-GpMsys2PacmanPath
    if (-not [string]::IsNullOrWhiteSpace($pacmanPath)) {
      $index = Get-GpPacmanLibraryIndex -PacmanPath $pacmanPath -Names $names
    }
  } elseif ($null -ne (Get-Command dpkg -ErrorAction SilentlyContinue)) {
    $index = Get-GpDpkgLibraryIndex -Names $names
  }

  $owned = [ordered]@{}
  $missing = [System.Collections.Generic.List[string]]::new()
  foreach ($library in $libraries) {
    $owner = $null
    if ($index.Candidates.ContainsKey($library.Name)) {
      $owner = $index.Candidates[$library.Name] | Where-Object { Test-GpSameLibrary -Packaged $library.FullName -Installed $_.Path } | Select-Object -First 1
    }
    if ($null -eq $owner) {
      $missing.Add($library.Name) | Out-Null
      continue
    }
    if (-not $owned.Contains($owner.Package)) {
      $owned[$owner.Package] = [System.Collections.Generic.List[string]]::new()
    }
    $owned[$owner.Package].Add($library.Name) | Out-Null
  }
  if ($owned.Count -eq 0) {
    return [pscustomobject]@{ Entries = @(); Missing = [string[]]@($missing | Sort-Object -Unique) }
  }

  $details = Get-GpInstalledPackageDetails -PacmanPath $pacmanPath -Packages ([string[]]@($owned.Keys))
  $runtimeRelative = $LicenseDirectory.Trim("/") + "/runtime"
  $entries = [System.Collections.Generic.List[psobject]]::new()
  $common = @{}
  foreach ($package in @($owned.Keys | Sort-Object)) {
    # Debian's names carry the architecture: libcairo2:amd64.
    $plainName = $package -replace ':.*$', ''
    if ($Platform -eq "windows") {
      $files = @(if ($index.Licenses.ContainsKey($package)) { $index.Licenses[$package] })
    } else {
      $files = @(Join-Path (Join-Path $DocumentationRoot $plainName) "copyright")
    }
    $files = @($files | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
    if ($files.Count -eq 0) {
      foreach ($name in $owned[$package]) { $missing.Add($name) | Out-Null }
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
    $entries.Add([pscustomobject]@{
      Name = $plainName
      Version = $detail.Version
      License = $detail.License
      Source = "Installed package that provided " + [string]::Join(", ", @($owned[$package] | Sort-Object -Unique))
      Homepage = $detail.Homepage
      StageRelativePath = $relative
      InstalledPath = $target
    }) | Out-Null
  }

  foreach ($name in @($common.Keys | Sort-Object)) {
    $source = Join-Path $CommonLicenseRoot $name
    if (Test-Path -LiteralPath $source -PathType Leaf) {
      $target = Ensure-GpDirectory -Path (Join-Path $PackageRoot "$runtimeRelative/common-licenses")
      [System.IO.File]::WriteAllBytes((Join-Path $target $name), [System.IO.File]::ReadAllBytes($source))
    }
  }

  return [pscustomobject]@{ Entries = @($entries.ToArray()); Missing = [string[]]@($missing | Sort-Object -Unique) }
}

function Get-GpMissingLicenseWarning {
  param(
    [string[]]$Missing = @()
  )

  if (@($Missing).Count -eq 0) {
    return $null
  }
  return ("No licence text was found for {0} runtime librar{1} in this package: {2}. Unless your own notices cover them, stage their licence files and list them in compliance.runtimeNotices." -f $Missing.Count, $(if ($Missing.Count -eq 1) { "y" } else { "ies" }), [string]::Join(", ", $Missing))
}
