Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Host-dependency planning and the MSYS2 and apt installers: host-setup.ps1.
. (Join-Path $PSScriptRoot "host-setup.ps1")
# The licence texts of bundled runtime libraries: runtime-licenses.ps1.
. (Join-Path $PSScriptRoot "runtime-licenses.ps1")
# Save-GpDownload: downloads.ps1.
. (Join-Path $PSScriptRoot "downloads.ps1")

function Get-GpToolRoot {
  return (Resolve-Path (Join-Path $PSScriptRoot "..\\..")).Path
}

function Copy-GpValue {
  param(
    [Parameter(Mandatory = $true)]
    [AllowNull()]
    [object]$Value
  )

  if ($null -eq $Value) {
    return $null
  }

  if ($Value -is [System.Collections.IDictionary]) {
    $copy = @{}
    foreach ($key in $Value.Keys) {
      $copy[$key] = Copy-GpValue -Value $Value[$key]
    }
    return $copy
  }

  if (($Value -is [System.Collections.IEnumerable]) -and -not ($Value -is [string])) {
    $items = @()
    foreach ($item in $Value) {
      $items += ,(Copy-GpValue -Value $item)
    }
    return ,$items
  }

  return $Value
}

function Convert-GpJsonObjectToHashtable {
  param(
    [Parameter(Mandatory = $true)]
    [AllowNull()]
    [object]$Value
  )

  if ($null -eq $Value) {
    return $null
  }

  if ($Value -is [System.Collections.IDictionary]) {
    $copy = @{}
    foreach ($key in $Value.Keys) {
      $copy[$key] = Convert-GpJsonObjectToHashtable -Value $Value[$key]
    }
    return $copy
  }

  if ($Value -is [System.Management.Automation.PSCustomObject]) {
    $copy = @{}
    foreach ($property in $Value.PSObject.Properties) {
      $copy[$property.Name] = Convert-GpJsonObjectToHashtable -Value $property.Value
    }
    return $copy
  }

  if (($Value -is [System.Collections.IEnumerable]) -and -not ($Value -is [string])) {
    $items = @()
    foreach ($item in $Value) {
      $items += ,(Convert-GpJsonObjectToHashtable -Value $item)
    }
    return ,$items
  }

  return $Value
}

function Merge-GpHashtable {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Base,
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Overlay
  )

  $merged = Copy-GpValue -Value $Base

  foreach ($key in $Overlay.Keys) {
    if ($merged.ContainsKey($key) -and
        ($merged[$key] -is [System.Collections.IDictionary]) -and
        ($Overlay[$key] -is [System.Collections.IDictionary])) {
      $merged[$key] = Merge-GpHashtable -Base $merged[$key] -Overlay $Overlay[$key]
    } else {
      $merged[$key] = Copy-GpValue -Value $Overlay[$key]
    }
  }

  return $merged
}

# Merges a platformOverrides entry over a manifest. Same rules as Merge-GpHashtable
# (objects merge recursively, arrays and scalars replace), plus: a null overlay value
# removes the key, so a platform can drop settings that do not apply to it.
function Merge-GpOverrideHashtable {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Base,
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Overlay
  )

  $merged = Copy-GpValue -Value $Base

  foreach ($key in $Overlay.Keys) {
    $value = $Overlay[$key]
    if ($null -eq $value) {
      if ($merged.Contains($key)) {
        $merged.Remove($key)
      }
      continue
    }

    if ($merged.Contains($key) -and
        ($merged[$key] -is [System.Collections.IDictionary]) -and
        ($value -is [System.Collections.IDictionary])) {
      $merged[$key] = Merge-GpOverrideHashtable -Base $merged[$key] -Overlay $value
    } else {
      $merged[$key] = Copy-GpValue -Value $value
    }
  }

  return $merged
}

function Resolve-GpPathRelativeToBase {
  param(
    [Parameter(Mandatory = $true)]
    [string]$BasePath,
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  if ([System.IO.Path]::IsPathRooted($Path)) {
    return [System.IO.Path]::GetFullPath($Path)
  }

  return [System.IO.Path]::GetFullPath((Join-Path $BasePath $Path))
}

function Test-GpWildcardPathPattern {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  return ($Path.IndexOfAny([char[]]@('*', '?', '[')) -ge 0)
}

function Resolve-GpValidationPathMatches {
  param(
    [Parameter(Mandatory = $true)]
    [string]$ResolvedPath
  )

  $matches = [System.Collections.Generic.List[string]]::new()
  foreach ($item in @(Resolve-Path -Path $ResolvedPath -ErrorAction SilentlyContinue)) {
    if ($null -ne $item -and -not [string]::IsNullOrWhiteSpace([string]$item.Path)) {
      $matches.Add([string]$item.Path) | Out-Null
    }
  }

  return [string[]]@($matches.ToArray() | Sort-Object -Unique)
}

function Convert-GpNativePathToPosix {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  $normalized = $Path -replace "\\", "/"
  if ($normalized -match "^([A-Za-z]):(/.*)?$") {
    $drive = $Matches[1].ToLowerInvariant()
    $rest = if ($Matches[2]) { $Matches[2] } else { "" }
    return "/$drive$rest"
  }

  return $normalized
}

function Convert-GpNativePathToWindows {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  if ($Path -match "^/([A-Za-z])(\/.*)?$") {
    $drive = $Matches[1].ToUpperInvariant()
    $rest = if ($Matches[2]) { $Matches[2] -replace "/", "\" } else { "" }
    return "${drive}:$rest"
  }

  return ($Path -replace "/", "\")
}

function Resolve-GpPatternTokens {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Pattern,
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Tokens
  )

  $resolved = $Pattern
  foreach ($key in $Tokens.Keys) {
    $resolved = $resolved.Replace("{$key}", [string]$Tokens[$key])
  }
  return $resolved
}

function Get-GpJsonFile {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  $resolvedPath = (Resolve-Path $Path).Path
  $json = Get-Content -Raw -Path $resolvedPath
  $command = Get-Command ConvertFrom-Json -ErrorAction Stop
  $supportsAsHashtable = $false
  foreach ($parameterSet in $command.ParameterSets) {
    foreach ($parameter in $parameterSet.Parameters) {
      if ($parameter.Name -eq "AsHashtable") {
        $supportsAsHashtable = $true
        break
      }
    }
    if ($supportsAsHashtable) {
      break
    }
  }

  if ($supportsAsHashtable) {
    return ($json | ConvertFrom-Json -AsHashtable)
  }

  return (Convert-GpJsonObjectToHashtable -Value ($json | ConvertFrom-Json))
}

function Get-GpManifestSchemaPath {
  return (Join-Path (Get-GpToolRoot) "schemas\\gnustep-packager.schema.json")
}

function Test-GpManifestSchema {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  $issues = [System.Collections.Generic.List[string]]::new()
  $schemaPath = Get-GpManifestSchemaPath
  if (-not (Test-Path $schemaPath)) {
    $issues.Add("Manifest schema not found: $schemaPath") | Out-Null
    return [string[]]$issues.ToArray()
  }

  if (-not (Get-Command Test-Json -ErrorAction SilentlyContinue)) {
    return [string[]]$issues.ToArray()
  }

  $json = Get-Content -Raw -Path (Resolve-Path $Path).Path
  $schemaErrors = @()
  $isValid = Test-Json -Json $json -SchemaFile $schemaPath -ErrorVariable schemaErrors -ErrorAction SilentlyContinue
  if (-not $isValid) {
    foreach ($schemaError in @($schemaErrors)) {
      $message = [string]$schemaError.ToString()
      if (-not [string]::IsNullOrWhiteSpace($message)) {
        $issues.Add($message) | Out-Null
      }
    }

    if ($issues.Count -eq 0) {
      $issues.Add("Manifest JSON did not satisfy the documented schema.") | Out-Null
    }
  }

  return [string[]]$issues.ToArray()
}

function Get-GpRequestedProfiles {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest
  )

  $profiles = [System.Collections.Generic.List[string]]::new()
  if ($Manifest.Contains("profiles")) {
    foreach ($profile in @($Manifest["profiles"])) {
      if (($profile -is [string]) -and (-not [string]::IsNullOrWhiteSpace($profile))) {
        $profiles.Add($profile.Trim()) | Out-Null
      }
    }
  }

  return [string[]]@($profiles | Select-Object -Unique)
}

function Resolve-GpProfileDefaultsPath {
  param(
    [Parameter(Mandatory = $true)]
    [string]$ProfileName
  )

  $toolRoot = Get-GpToolRoot
  $profilePath = Join-Path $toolRoot ("defaults\\profiles\\{0}.json" -f $ProfileName)
  if (-not (Test-Path $profilePath)) {
    throw "Unknown manifest profile '$ProfileName'. Expected defaults file: $profilePath"
  }

  return $profilePath
}

function Get-GpDefaultManifest {
  param(
    [string[]]$Profiles = @()
  )

  $toolRoot = Get-GpToolRoot
  $merged = @{}

  foreach ($path in @(
    (Join-Path $toolRoot "defaults\\core\\defaults.json"),
    (Join-Path $toolRoot "defaults\\backends\\msi\\defaults.json"),
    (Join-Path $toolRoot "defaults\\backends\\appimage\\defaults.json"),
    (Join-Path $toolRoot "defaults\\backends\\dmg\\defaults.json")
  )) {
    $merged = Merge-GpHashtable -Base $merged -Overlay (Get-GpJsonFile -Path $path)
  }

  foreach ($profileName in @($Profiles)) {
    if (-not [string]::IsNullOrWhiteSpace($profileName)) {
      $merged = Merge-GpHashtable -Base $merged -Overlay (Get-GpJsonFile -Path (Resolve-GpProfileDefaultsPath -ProfileName $profileName))
    }
  }

  return $merged
}

function Get-GpSupportedPlatforms {
  return [string[]]@("windows", "linux", "macos")
}

function Resolve-GpTargetPlatform {
  param(
    [string]$Platform,
    [string]$Backend
  )

  if (-not [string]::IsNullOrWhiteSpace($Platform)) {
    $value = $Platform.Trim().ToLowerInvariant()
    if ($value -notin @(Get-GpSupportedPlatforms)) {
      throw "Unsupported target platform '$Platform'. Expected one of: $([string]::Join(', ', @(Get-GpSupportedPlatforms)))."
    }
    return $value
  }

  if (-not [string]::IsNullOrWhiteSpace($Backend)) {
    $required = Get-GpBackendRequiredPlatform -Backend $Backend.Trim()
    if (-not [string]::IsNullOrWhiteSpace($required)) {
      return $required
    }
  }

  return (Get-GpHostEnvironment).Platform
}

function Apply-GpPlatformOverrides {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest,
    [string]$Platform
  )

  if ([string]::IsNullOrWhiteSpace($Platform) -or
      -not $Manifest.Contains("platformOverrides") -or
      -not ($Manifest["platformOverrides"] -is [System.Collections.IDictionary]) -or
      -not $Manifest["platformOverrides"].Contains($Platform) -or
      -not ($Manifest["platformOverrides"][$Platform] -is [System.Collections.IDictionary])) {
    return (Copy-GpValue -Value $Manifest)
  }

  return (Merge-GpOverrideHashtable -Base $Manifest -Overlay $Manifest["platformOverrides"][$Platform])
}

function Resolve-GpManifestData {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest,
    [string]$Platform
  )

  $effective = Apply-GpPlatformOverrides -Manifest $Manifest -Platform $Platform
  $defaults = Get-GpDefaultManifest -Profiles (Get-GpRequestedProfiles -Manifest $effective)
  $resolved = Merge-GpHashtable -Base $defaults -Overlay $effective
  $resolved = Apply-GpDeclarativeThemeDefaults -Manifest $resolved -Platform $Platform
  return (Apply-GpDeclarativePackagedDefaults -Manifest $resolved)
}

function Resolve-GpPackageVersionOverride {
  param(
    [string]$RequestedVersion
  )

  if (-not [string]::IsNullOrWhiteSpace($RequestedVersion)) {
    return $RequestedVersion
  }

  if (-not [string]::IsNullOrWhiteSpace($env:GP_PACKAGE_VERSION_OVERRIDE)) {
    return [string]$env:GP_PACKAGE_VERSION_OVERRIDE
  }

  return $null
}

function Apply-GpManifestOverrides {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest,
    [string]$PackageVersion
  )

  $overridden = Copy-GpValue -Value $Manifest

  if (-not [string]::IsNullOrWhiteSpace($PackageVersion)) {
    if (-not $overridden.Contains("package") -or -not ($overridden["package"] -is [System.Collections.IDictionary])) {
      $overridden["package"] = @{}
    }
    $overridden["package"]["version"] = $PackageVersion
  }

  return $overridden
}

function Get-GpHostPlatform {
  if ($IsMacOS) {
    return "macos"
  }

  try {
    $platform = [System.Environment]::OSVersion.Platform
    if ($platform -eq [System.PlatformID]::Win32NT) {
      return "windows"
    }

    if ($platform -eq [System.PlatformID]::Unix) {
      return "linux"
    }
  } catch {
  }

  if ($env:OS -eq "Windows_NT") {
    return "windows"
  }

  return "unknown"
}

function Get-GpThemeTargetPlatform {
  param(
    [string]$Backend
  )

  if (-not [string]::IsNullOrWhiteSpace($Backend)) {
    $platform = Get-GpBackendRequiredPlatform -Backend $Backend
    if (-not [string]::IsNullOrWhiteSpace($platform)) {
      return $platform
    }
  }

  return Get-GpHostPlatform
}

function Test-GpThemeInputApplies {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$ThemeInput,
    [string]$Backend,
    [string]$Platform
  )

  $targetPlatform = if (-not [string]::IsNullOrWhiteSpace($Platform)) {
    $Platform
  } else {
    Get-GpThemeTargetPlatform -Backend $Backend
  }

  $platforms = @()
  if ($ThemeInput.Contains("platforms")) {
    $platforms = @($ThemeInput["platforms"])
  }

  foreach ($item in @($platforms)) {
    if (-not ($item -is [string])) {
      continue
    }

    $value = ([string]$item).Trim().ToLowerInvariant()
    if ($value -eq $targetPlatform) {
      return $true
    }

    if (-not [string]::IsNullOrWhiteSpace($Backend) -and $value -eq $Backend.ToLowerInvariant()) {
      return $true
    }
  }

  return $false
}

# The platforms (windows, linux, macos) a theme input is for: its platforms
# entries, with backend names (msi, appimage, dmg) read as their platform.
function Get-GpThemeInputTargetPlatforms {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$ThemeInput
  )

  $platforms = [System.Collections.Generic.List[string]]::new()
  foreach ($item in @($ThemeInput.Platforms)) {
    if ([string]::IsNullOrWhiteSpace([string]$item)) {
      continue
    }
    $value = ([string]$item).Trim().ToLowerInvariant()
    $backendPlatform = Get-GpBackendRequiredPlatform -Backend $value
    if (-not [string]::IsNullOrWhiteSpace($backendPlatform)) {
      $value = $backendPlatform
    }
    if (-not $platforms.Contains($value)) {
      $platforms.Add($value) | Out-Null
    }
  }

  return [string[]]@($platforms.ToArray())
}

function Get-GpThemeInputs {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest,
    [string]$Backend,
    [string]$Platform,
    [switch]$ActiveOnly
  )

  $items = [System.Collections.Generic.List[psobject]]::new()
  if (-not $Manifest.Contains("themeInputs")) {
    return @()
  }

  $index = 0
  foreach ($item in @($Manifest["themeInputs"])) {
    if (-not ($item -is [System.Collections.IDictionary])) {
      $index += 1
      continue
    }

    $applies = Test-GpThemeInputApplies -ThemeInput $item -Backend $Backend -Platform $Platform
    if ($ActiveOnly -and -not $applies) {
      $index += 1
      continue
    }

    $build = if ($item.Contains("build") -and ($item["build"] -is [System.Collections.IDictionary])) {
      $item["build"]
    } else {
      @{}
    }

    $themeName = $(if ($item.Contains("name")) { [string]$item["name"] } else { $null })
    $licenseEntries = @()
    if ($item.Contains("licenses") -and ($item["licenses"] -is [System.Collections.IEnumerable]) -and -not ($item["licenses"] -is [string])) {
      $licenseEntries = @(@($item["licenses"]) | Where-Object { ($_ -is [System.Collections.IDictionary]) -and $_.Contains("file") -and -not [string]::IsNullOrWhiteSpace([string]$_["file"]) })
    }
    $licenses = @(
      foreach ($licenseEntry in $licenseEntries) {
        $licenseFile = ([string]$licenseEntry["file"]) -replace "\\", "/"
        $licenseFileName = [System.IO.Path]::GetFileName($licenseFile)
        $defaultName = if ($licenseEntries.Count -gt 1) { "{0} theme ({1})" -f $themeName, $licenseFileName } else { "{0} theme" -f $themeName }
        [pscustomobject]@{
          File = $licenseFile
          FileName = $licenseFileName
          Name = $(if ($licenseEntry.Contains("name") -and -not [string]::IsNullOrWhiteSpace([string]$licenseEntry["name"])) { [string]$licenseEntry["name"] } else { $defaultName })
          License = $(if ($licenseEntry.Contains("license") -and -not [string]::IsNullOrWhiteSpace([string]$licenseEntry["license"])) { [string]$licenseEntry["license"] } else { $null })
        }
      }
    )

    $items.Add([pscustomobject]@{
      Index = $index
      Name = $themeName
      Repo = $(if ($item.Contains("repo")) { [string]$item["repo"] } else { $null })
      Ref = $(if ($item.Contains("ref")) { [string]$item["ref"] } else { $null })
      Platforms = [string[]]@($item["platforms"])
      Required = [bool]($item.Contains("required") -and $item["required"])
      Default = [bool]($item.Contains("default") -and $item["default"])
      WorkspacePath = $(if ($item.Contains("workspacePath")) { [string]$item["workspacePath"] } else { $null })
      SourceSubdirectory = $(if ($item.Contains("sourceSubdirectory")) { ([string]$item["sourceSubdirectory"] -replace '\\', '/').Trim('/') } else { $null })
      BuildCommand = $(if ($build.Contains("command")) { [string]$build["command"] } else { $null })
      InstallCommand = $(if ($build.Contains("installCommand")) { [string]$build["installCommand"] } else { $null })
      BuildEnvironment = $(if ($build.Contains("environment") -and ($build["environment"] -is [System.Collections.IDictionary])) { [hashtable](Copy-GpValue -Value $build["environment"]) } else { @{} })
      Licenses = @($licenses)
      Applies = [bool]$applies
      Source = ("themeInputs[{0}]" -f $index)
    }) | Out-Null
    $index += 1
  }

  return @($items.ToArray())
}

function Get-GpThemeInputByName {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest,
    [Parameter(Mandatory = $true)]
    [string]$Name,
    [string]$Backend
  )

  foreach ($theme in @(Get-GpThemeInputs -Manifest $Manifest -Backend $Backend -ActiveOnly)) {
    if ([string]$theme.Name -eq $Name) {
      return $theme
    }
  }

  return $null
}

# packagedDefaults.defaultTheme for the target platform. A default theme
# that names a theme input is only for that input's platforms: on any other
# platform it is dropped (an MSI-only WinUITheme is not the AppImage's
# default). Without one, the single theme input marked default for the
# platform supplies it. Without a platform, every theme input counts.
function Apply-GpDeclarativeThemeDefaults {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest,
    [string]$Platform
  )

  $resolved = Copy-GpValue -Value $Manifest
  $packagedDefaults = if ($resolved.Contains("packagedDefaults") -and ($resolved["packagedDefaults"] -is [System.Collections.IDictionary])) {
    $resolved["packagedDefaults"]
  } else {
    @{}
  }

  $themes = @(Get-GpThemeInputs -Manifest $resolved)
  $targetsPlatform = {
    param($theme)
    [string]::IsNullOrWhiteSpace($Platform) -or ($Platform.ToLowerInvariant() -in @(Get-GpThemeInputTargetPlatforms -ThemeInput $theme))
  }

  if ($packagedDefaults.Contains("defaultTheme") -and -not [string]::IsNullOrWhiteSpace([string]$packagedDefaults["defaultTheme"])) {
    $named = @($themes | Where-Object { [string]$_.Name -eq [string]$packagedDefaults["defaultTheme"] })
    if ($named.Count -eq 0 -or @($named | Where-Object { & $targetsPlatform $_ }).Count -gt 0) {
      return $resolved
    }
    $packagedDefaults.Remove("defaultTheme")
  }

  $defaults = [System.Collections.Generic.List[string]]::new()
  foreach ($theme in $themes) {
    if ($theme.Default -and (& $targetsPlatform $theme) -and -not [string]::IsNullOrWhiteSpace([string]$theme.Name) -and -not $defaults.Contains([string]$theme.Name)) {
      $defaults.Add([string]$theme.Name) | Out-Null
    }
  }

  if ($defaults.Count -eq 1) {
    if (-not $resolved.Contains("packagedDefaults") -or -not ($resolved["packagedDefaults"] -is [System.Collections.IDictionary])) {
      $resolved["packagedDefaults"] = @{}
    }
    $resolved["packagedDefaults"]["defaultTheme"] = $defaults[0]
  }

  return $resolved
}

# Lays a CLANG64 MSYS2 package (.pkg.tar.zst) over a GNUstep toolchain root
# that pacman doesn't manage, such as gnustep-cli-new's: its files replace the
# ones under <root>\clang64, and under <root> itself when the root also holds
# a flattened copy of the prefix (a lib\GNUstep beside clang64). Returns the
# package's files, relative to its prefix.
function Install-GpMsys2PackageOverlay {
  param(
    [Parameter(Mandatory = $true)]
    [string]$PackagePath,
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [Parameter(Mandatory = $true)]
    [string]$TarPath,
    [string]$Prefix = "clang64",
    # Leave the whole package out when the root already has any of its files.
    # For hostDependencies libraries: the toolchain's own copy of a library its
    # GNUstep was built against must not be replaced by MSYS2's current one.
    # Carried packages (msys2-package-urls) replace on purpose, so they don't set it.
    [switch]$SkipIfCarried,
    # Paths under $Root, such as clang64/bin/gnustep-gui-0.dll, that this
    # package must not replace: the files a gnustep-cli-new patch layer carries.
    # A package that would overwrite one is refused before anything is copied.
    [string[]]$ProtectedPaths = @()
  )

  $extractRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-msys2-overlay-" + [guid]::NewGuid().ToString("N"))
  New-Item -ItemType Directory -Force -Path $extractRoot | Out-Null
  try {
    # MSYS2's tar: --force-local keeps the drive letter's colon from naming a remote host.
    & $TarPath --force-local --zstd -xf ($PackagePath -replace '\\', '/') -C ($extractRoot -replace '\\', '/') 2>&1 | Out-Host
    if ($LASTEXITCODE -ne 0) {
      throw "Unable to unpack $PackagePath with $TarPath (exit $LASTEXITCODE)."
    }

    $packagePrefix = Join-Path $extractRoot $Prefix
    if (-not (Test-Path -LiteralPath $packagePrefix -PathType Container)) {
      throw "$PackagePath has no $Prefix\ prefix; only $Prefix packages can be laid over $Root."
    }

    $targets = [System.Collections.Generic.List[string]]::new()
    $prefixTarget = Join-Path $Root $Prefix
    if (Test-Path -LiteralPath $prefixTarget -PathType Container) {
      $targets.Add($prefixTarget) | Out-Null
    }
    if (Test-Path -LiteralPath (Join-Path $Root "lib\GNUstep") -PathType Container) {
      $targets.Add($Root) | Out-Null
    }
    if ($targets.Count -eq 0) {
      throw "$Root has neither $Prefix\ nor a flattened lib\GNUstep to lay $PackagePath over."
    }

    $files = @(Get-ChildItem -LiteralPath $packagePrefix -Recurse -File | ForEach-Object {
      $_.FullName.Substring($packagePrefix.Length).TrimStart('\', '/')
    })
    if (@($ProtectedPaths).Count -gt 0) {
      $protected = @{}
      foreach ($path in @($ProtectedPaths)) { $protected[(($path -replace '\\', '/').TrimStart('/')).ToLowerInvariant()] = $true }
      $clashes = @($files | ForEach-Object { "$Prefix/" + ($_ -replace '\\', '/') } | Where-Object { $protected.ContainsKey($_.ToLowerInvariant()) })
      if ($clashes.Count -gt 0) {
        throw ("{0} would replace {1} file(s) the toolchain's patch layer carries: {2}. Drop it from msys2-package-urls, or use toolchain-variant: stock." -f [System.IO.Path]::GetFileName($PackagePath), $clashes.Count, [string]::Join(", ", $clashes))
      }
    }
    if ($SkipIfCarried) {
      $carried = @(foreach ($target in $targets) { foreach ($relative in $files) {
        if (Test-Path -LiteralPath (Join-Path $target $relative)) { Join-Path $target $relative }
      } })
      if ($carried.Count -gt 0) {
        return [pscustomobject]@{
          Files = [string[]]@()
          Targets = [string[]]@($targets.ToArray())
          Skipped = $true
          CarriedFiles = [string[]]$carried
        }
      }
    }

    foreach ($target in $targets) {
      foreach ($relative in $files) {
        $destination = Join-Path $target $relative
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
        Copy-Item -LiteralPath (Join-Path $packagePrefix $relative) -Destination $destination -Force
      }
    }

    return [pscustomobject]@{
      Files = [string[]]$files
      Targets = [string[]]@($targets.ToArray())
      Skipped = $false
      CarriedFiles = [string[]]@()
    }
  }
  finally {
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $extractRoot
  }
}

# When the packaging pipeline fails, the cause is in a log under outputs.logRoot
# that's only reachable by downloading the logs artifact. This picks the newest
# pipeline log and pulls out what a reader needs on the run page: the error
# lines, the last lines, and compiler errors as file/line annotations.
function Get-GpFailureLogSummary {
  param(
    [Parameter(Mandatory = $true)]
    [string]$LogRoot,
    [int]$TailLines = 40,
    [int]$MaxErrorLines = 30
  )

  if (-not (Test-Path -LiteralPath $LogRoot)) {
    return $null
  }
  # gnustep-cli-new keeps its own diagnostics, which have their own upload.
  $log = Get-ChildItem -LiteralPath $LogRoot -Recurse -File -Filter "*.log" |
    Where-Object { $_.FullName -notmatch '[\\/]gnustep-cli-new[\\/]' } |
    Sort-Object LastWriteTimeUtc, FullName |
    Select-Object -Last 1
  if (-not $log) {
    return $null
  }

  $ansi = [regex]'\x1b\[[0-9;]*[A-Za-z]'
  $lines = @(Get-Content -LiteralPath $log.FullName | ForEach-Object { $ansi.Replace([string]$_, "").TrimEnd() })
  $errorPattern = '(?i)(\b(fatal )?error\b\s*:|^\s*FAILED[:\s]|\*\*\* \[|\bnot found\b|^Exception:|\bthrow\b.*"|required packages were not found)'
  $errorLines = [System.Collections.Generic.List[string]]::new()
  foreach ($line in $lines) {
    if ($line -match $errorPattern -and -not $errorLines.Contains($line)) {
      $errorLines.Add($line) | Out-Null
      if ($errorLines.Count -ge $MaxErrorLines) { break }
    }
  }

  $compilerError = [regex]'^(?<file>[^\s:][^:]*?|[A-Za-z]:[\\/][^:]*?):(?<line>\d+):(?:(?<col>\d+):)?\s*(?:fatal )?error:\s*(?<message>.+)$'
  $annotations = [System.Collections.Generic.List[object]]::new()
  foreach ($line in $errorLines) {
    $match = $compilerError.Match($line.Trim())
    if ($match.Success) {
      $annotations.Add([pscustomobject]@{
        File = $match.Groups["file"].Value
        Line = [int]$match.Groups["line"].Value
        Column = if ($match.Groups["col"].Success) { [int]$match.Groups["col"].Value } else { 0 }
        Message = $match.Groups["message"].Value
      }) | Out-Null
    }
  }

  $tailStart = [Math]::Max(0, $lines.Count - $TailLines)
  return [pscustomobject]@{
    LogPath = $log.FullName
    ErrorLines = [string[]]$errorLines.ToArray()
    TailLines = [string[]]@(if ($lines.Count -gt 0) { $lines[$tailStart..($lines.Count - 1)] })
    Annotations = @($annotations.ToArray())
  }
}

function Format-GpFailureSummaryMarkdown {
  param(
    [Parameter(Mandatory = $true)]
    [object]$Summary,
    [string]$StepName = "Run Packaging Pipeline"
  )

  $fence = '```'
  $parts = [System.Collections.Generic.List[string]]::new()
  $parts.Add("### $StepName failed") | Out-Null
  $parts.Add("") | Out-Null
  $parts.Add("Log: ``$($Summary.LogPath)`` (full copy in the logs artifact)") | Out-Null
  if (@($Summary.ErrorLines).Count -gt 0) {
    $parts.Add("") | Out-Null
    $parts.Add("**Error lines**") | Out-Null
    $parts.Add($fence + "text") | Out-Null
    foreach ($line in $Summary.ErrorLines) { $parts.Add($line) | Out-Null }
    $parts.Add($fence) | Out-Null
  }
  $parts.Add("") | Out-Null
  $parts.Add("**Last $(@($Summary.TailLines).Count) lines**") | Out-Null
  $parts.Add($fence + "text") | Out-Null
  foreach ($line in $Summary.TailLines) { $parts.Add($line) | Out-Null }
  $parts.Add($fence) | Out-Null
  return [string]::Join("`n", $parts)
}

# GitHub workflow commands: ::error file=...,line=...::message
function Format-GpFailureAnnotation {
  param([Parameter(Mandatory = $true)][object]$Annotation)

  $escapeData = { param($v) ([string]$v).Replace('%', '%25').Replace("`r", '%0D').Replace("`n", '%0A') }
  $escapeProperty = { param($v) (& $escapeData $v).Replace(':', '%3A').Replace(',', '%2C') }
  $properties = "file=$(& $escapeProperty $Annotation.File),line=$($Annotation.Line)"
  if ($Annotation.Column -gt 0) {
    $properties += ",col=$($Annotation.Column)"
  }
  return "::error $properties::$(& $escapeData $Annotation.Message)"
}

# The gnustep-cli-new release a GitHub release-asset URL comes from:
# .../releases/download/<tag>/<asset>. $null for any other URL.
function Get-GpGnustepCliReleaseTag {
  param([string]$Url)

  if ([string]::IsNullOrWhiteSpace($Url)) {
    return $null
  }
  if ($Url -match '/releases/download/(?<tag>[^/]+)/[^/]+$') {
    return $Matches["tag"]
  }
  return $null
}

# A caller that pins gnustep-cli-manifest-url and leaves the bootstrap on the
# packager's default runs one release's bootstrap against another's manifest.
# That works between stable releases but not with a -dev manifest, whose
# signature the tagged bootstraps don't trust. Returns the warning text, or
# $null when both come from the same release or either isn't a release URL.
function Get-GpGnustepCliPinWarning {
  param(
    [string]$ManifestUrl,
    [string]$BootstrapUrl
  )

  $manifestTag = Get-GpGnustepCliReleaseTag -Url $ManifestUrl
  $bootstrapTag = Get-GpGnustepCliReleaseTag -Url $BootstrapUrl
  if (-not $manifestTag -or -not $bootstrapTag -or $manifestTag -eq $bootstrapTag) {
    return $null
  }
  $message = "gnustep-cli-manifest-url is from $manifestTag but the bootstrap is from $bootstrapTag. "
  if ($manifestTag -match '-dev$|-dev\b') {
    $message += "A $manifestTag manifest is signed with the development key, which the $bootstrapTag bootstrap doesn't trust, so setup will be refused. "
  } else {
    $message += "Stable releases have worked across this gap (a v0.1.7 manifest with the v0.1.8 bootstrap), but the pair isn't tested together. "
  }
  $message += "Drop gnustep-cli-manifest-url to follow the packager's default, or pin gnustep-cli-bootstrap-url and both bootstrap digests to $manifestTag too."
  return $message
}

# The "Depends On" names from `pacman -Qi` / `pacman -Si` output, without
# version constraints. pacman wraps a long field onto indented lines.
function ConvertFrom-GpPacmanInfoDepends {
  param([string[]]$Lines)

  $value = [System.Collections.Generic.List[string]]::new()
  $inField = $false
  foreach ($line in @($Lines)) {
    if ($line -match '^Depends On\s*:\s*(.*)$') {
      $inField = $true
      $value.Add($Matches[1]) | Out-Null
    } elseif ($inField -and $line -match '^\s+(\S.*)$' -and $line -notmatch '^\S') {
      $value.Add($Matches[1]) | Out-Null
    } elseif ($inField) {
      break
    }
  }
  $names = @(
    foreach ($token in @(([string]::Join(" ", $value)) -split '\s+')) {
      $name = ($token -replace '[<>=].*$', '').Trim()
      if ($name -and $name -ne "None") { $name }
    }
  )
  return [string[]]$names
}

# The listed CLANG64 packages plus the CLANG64 packages they depend on, each
# with what pulled it in. GetDependencies is called with a package name and
# returns its dependency names. Non-CLANG64 dependencies (MSYS shell packages)
# are left out: the toolchain's runtime never loads them.
function Resolve-GpMsys2PackageClosure {
  param(
    [string[]]$Packages,
    [Parameter(Mandatory = $true)]
    [scriptblock]$GetDependencies,
    [int]$Limit = 200
  )

  $clang64 = "mingw-w64-clang-x86_64-*"
  $result = [System.Collections.Generic.List[object]]::new()
  $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
  $queue = [System.Collections.Generic.Queue[object]]::new()
  foreach ($package in @($Packages | Where-Object { $_ -like $clang64 })) {
    if ($seen.Add($package)) {
      $queue.Enqueue([pscustomobject]@{ Name = $package; RequiredBy = $null })
    }
  }
  while ($queue.Count -gt 0) {
    $item = $queue.Dequeue()
    $result.Add($item) | Out-Null
    if ($result.Count -ge $Limit) {
      throw "More than $Limit CLANG64 packages in the dependency closure of: $([string]::Join(', ', @($Packages)))."
    }
    foreach ($dependency in @(& $GetDependencies $item.Name)) {
      if ($dependency -like $clang64 -and $seen.Add($dependency)) {
        $queue.Enqueue([pscustomobject]@{ Name = $dependency; RequiredBy = $item.Name })
      }
    }
  }
  return @($result.ToArray())
}

# The manifest's MSYS2 packages that must also reach the gnustep-cli-new
# toolchain. setup-msys2 installs hostDependencies.windows.msys2Packages into
# the bootstrap shell, but an app built with `gnustep build` runs make inside
# the toolchain's own MSYS2 runtime: its pkg-config searches only the
# toolchain's prefix, and the MSI stages that runtime, not the shell. So a
# CLANG64 library such as libvterm was installed yet not found ("required
# packages were not found: vterm"). Only CLANG64 packages are laid over the
# toolchain; shell tools (make, curl) stay in the shell.
function Get-GpMsys2ToolchainOverlayPackages {
  param([string[]]$Packages)

  return [string[]]@(@($Packages) | Where-Object { $_ -like "mingw-w64-clang-x86_64-*" } | Select-Object -Unique)
}

function Get-GpManifestContext {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path,
    [string]$PackageVersion,
    [string]$Backend,
    [string]$Platform
  )

  $resolvedPath = (Resolve-Path $Path).Path
  $rawManifest = Get-GpJsonFile -Path $resolvedPath
  $versionOverride = Resolve-GpPackageVersionOverride -RequestedVersion $PackageVersion
  $targetPlatform = Resolve-GpTargetPlatform -Platform $Platform -Backend $Backend
  $resolvedManifest = Resolve-GpManifestData -Manifest $rawManifest -Platform $targetPlatform
  $resolvedManifest = Apply-GpManifestOverrides -Manifest $resolvedManifest -PackageVersion $versionOverride
  $manifestRoot = Split-Path -Parent $resolvedPath
  $toolRoot = Get-GpToolRoot

  return [pscustomobject]@{
    ToolRoot               = $toolRoot
    ManifestPath           = $resolvedPath
    ManifestRoot           = $manifestRoot
    RawManifest            = $rawManifest
    Manifest               = $resolvedManifest
    PackageVersionOverride = $versionOverride
    TargetPlatform         = $targetPlatform
    PlatformOverrideApplied = [bool]($rawManifest.Contains("platformOverrides") -and
      ($rawManifest["platformOverrides"] -is [System.Collections.IDictionary]) -and
      $rawManifest["platformOverrides"].Contains($targetPlatform))
  }
}

function New-GpLaunchEnvironmentEntry {
  param(
    [AllowNull()]
    [string]$Value,
    [ValidateSet("override", "ifUnset", "prepend")]
    [string]$Policy = "override",
    [AllowNull()]
    [string]$HostDefault = $null
  )

  $entry = [ordered]@{
    value = $Value
    policy = $Policy
  }
  # prepend only: the host value assumed when the variable is unset.
  if (-not [string]::IsNullOrEmpty($HostDefault)) {
    $entry["hostDefault"] = $HostDefault
  }
  return $entry
}

function Get-GpNormalizedLaunchEnvironment {
  param(
    [AllowNull()]
    [object]$Environment
  )

  $normalized = @{}
  if (-not ($Environment -is [System.Collections.IDictionary])) {
    return $normalized
  }

  foreach ($key in $Environment.Keys) {
    if ([string]::IsNullOrWhiteSpace([string]$key)) {
      continue
    }

    $entry = $Environment[$key]
    if ($entry -is [System.Collections.IDictionary]) {
      $value = if ($entry.Contains("value")) { [string]$entry["value"] } else { $null }
      $policy = if ($entry.Contains("policy") -and -not [string]::IsNullOrWhiteSpace([string]$entry["policy"])) {
        [string]$entry["policy"]
      } else {
        "override"
      }
      $hostDefault = if ($entry.Contains("hostDefault")) { [string]$entry["hostDefault"] } else { $null }
      $normalized[[string]$key] = New-GpLaunchEnvironmentEntry -Value $value -Policy $policy -HostDefault $hostDefault
    } else {
      $normalized[[string]$key] = New-GpLaunchEnvironmentEntry -Value ([string]$entry) -Policy "override"
    }
  }

  return $normalized
}

function Get-GpPackagedDefaults {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest
  )

  function Get-GpPackagedDefaultScalarType {
    param(
      [Parameter(Mandatory = $true)]
      [AllowNull()]
      [object]$Value
    )

    if ($Value -is [string]) {
      return "string"
    }
    if ($Value -is [bool]) {
      return "bool"
    }
    if ($Value -is [byte] -or
        $Value -is [sbyte] -or
        $Value -is [int16] -or
        $Value -is [uint16] -or
        $Value -is [int32] -or
        $Value -is [uint32] -or
        $Value -is [int64] -or
        $Value -is [uint64]) {
      return "integer"
    }
    if ($Value -is [single] -or
        $Value -is [double] -or
        $Value -is [decimal]) {
      return "number"
    }

    return $null
  }

  $packagedDefaults = if ($Manifest.Contains("packagedDefaults") -and ($Manifest["packagedDefaults"] -is [System.Collections.IDictionary])) {
    $Manifest["packagedDefaults"]
  } else {
    @{}
  }

  $defaultTheme = if ($packagedDefaults.Contains("defaultTheme") -and -not [string]::IsNullOrWhiteSpace([string]$packagedDefaults["defaultTheme"])) {
    [string]$packagedDefaults["defaultTheme"]
  } else {
    $null
  }

  $packageId = $null
  if ($Manifest.Contains("package") -and ($Manifest["package"] -is [System.Collections.IDictionary]) -and
      $Manifest["package"].Contains("id") -and -not [string]::IsNullOrWhiteSpace([string]$Manifest["package"]["id"])) {
    $packageId = [string]$Manifest["package"]["id"]
  }

  $appDomainDefaults = $null
  if ($packagedDefaults.Contains("appDomain") -and ($packagedDefaults["appDomain"] -is [System.Collections.IDictionary])) {
    $appDomain = $packagedDefaults["appDomain"]
    $domainName = if ($appDomain.Contains("domain") -and -not [string]::IsNullOrWhiteSpace([string]$appDomain["domain"])) {
      [string]$appDomain["domain"]
    } else {
      $packageId
    }

    $entries = [System.Collections.Generic.List[psobject]]::new()
    if ($appDomain.Contains("values") -and ($appDomain["values"] -is [System.Collections.IDictionary])) {
      foreach ($key in ($appDomain["values"].Keys | Sort-Object)) {
        $value = $appDomain["values"][$key]
        $type = Get-GpPackagedDefaultScalarType -Value $value
        if (-not [string]::IsNullOrWhiteSpace([string]$key) -and -not [string]::IsNullOrWhiteSpace($type)) {
          $entries.Add([pscustomobject]@{
            Key = [string]$key
            Type = $type
            Value = $value
          }) | Out-Null
        }
      }
    }

    if (-not [string]::IsNullOrWhiteSpace($domainName) -and $entries.Count -gt 0) {
      $appDomainDefaults = [pscustomobject]@{
        Domain = $domainName
        Entries = @($entries.ToArray())
      }
    }
  }

  return [pscustomobject]@{
    DefaultTheme = $defaultTheme
    AppDomain = $appDomainDefaults
  }
}

function Apply-GpDeclarativePackagedDefaults {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest
  )

  $resolved = Copy-GpValue -Value $Manifest
  $packagedDefaults = Get-GpPackagedDefaults -Manifest $resolved
  if ([string]::IsNullOrWhiteSpace([string]$packagedDefaults.DefaultTheme)) {
    return $resolved
  }

  if (-not $resolved.Contains("launch") -or -not ($resolved["launch"] -is [System.Collections.IDictionary])) {
    $resolved["launch"] = @{}
  }

  if (-not $resolved["launch"].Contains("env") -or -not ($resolved["launch"]["env"] -is [System.Collections.IDictionary])) {
    $resolved["launch"]["env"] = @{}
  }

  if (-not $resolved["launch"]["env"].Contains("GSTheme")) {
    $resolved["launch"]["env"]["GSTheme"] = New-GpLaunchEnvironmentEntry -Value $packagedDefaults.DefaultTheme -Policy "ifUnset"
  }

  return $resolved
}

function Test-GpManifest {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest
  )

  $issues = [System.Collections.Generic.List[string]]::new()

  function Add-Issue {
    param([string]$Message)
    $issues.Add($Message) | Out-Null
  }

  function Test-StringValue {
    param([object]$Value)
    return ($Value -is [string]) -and (-not [string]::IsNullOrWhiteSpace($Value))
  }

  function Require-Object {
    param(
      [System.Collections.IDictionary]$Parent,
      [string]$Key,
      [string]$Label
    )

    if (-not $Parent.Contains($Key) -or -not ($Parent[$Key] -is [System.Collections.IDictionary])) {
      Add-Issue "Missing required object: $Label"
      return $null
    }
    return $Parent[$Key]
  }

  function Require-String {
    param(
      [System.Collections.IDictionary]$Parent,
      [string]$Key,
      [string]$Label
    )

    if (-not $Parent.Contains($Key) -or -not (Test-StringValue $Parent[$Key])) {
      Add-Issue "Missing required string: $Label"
    }
  }

  function Require-Boolean {
    param(
      [System.Collections.IDictionary]$Parent,
      [string]$Key,
      [string]$Label
    )

    if (-not $Parent.Contains($Key) -or -not ($Parent[$Key] -is [bool])) {
      Add-Issue "Missing required boolean: $Label"
    }
  }

  function Test-LaunchEnvEntry {
    param(
      [string]$Key,
      [AllowNull()]
      [object]$Value,
      [string]$Label
    )

    if ($Value -is [string]) {
      return
    }

    if (-not ($Value -is [System.Collections.IDictionary])) {
      Add-Issue "$Label.$Key must be a string or an object."
      return
    }

    if (-not $Value.Contains("value") -or -not ($Value["value"] -is [string])) {
      Add-Issue "$Label.$Key.value must be a string."
    }

    if ($Value.Contains("policy")) {
      if (-not (Test-StringValue $Value["policy"])) {
        Add-Issue "$Label.$Key.policy must be a non-empty string when present."
      } elseif ([string]$Value["policy"] -notin @("override", "ifUnset", "prepend")) {
        Add-Issue "$Label.$Key.policy must be one of: override, ifUnset, prepend."
      }
    }

    if ($Value.Contains("hostDefault")) {
      if (-not ($Value["hostDefault"] -is [string])) {
        Add-Issue "$Label.$Key.hostDefault must be a string."
      } elseif ([string]$Value["policy"] -ne "prepend") {
        Add-Issue "$Label.$Key.hostDefault is only used with policy prepend."
      }
    }
  }

  function Test-IntegerAtLeast {
    param(
      [AllowNull()]
      [object]$Value,
      [int]$Minimum
    )

    $parsedValue = 0
    return [int]::TryParse([string]$Value, [ref]$parsedValue) -and ($parsedValue -ge $Minimum)
  }

  function Test-PackageContractContentItem {
    param(
      [AllowNull()]
      [object]$Item,
      [string]$Label
    )

    if (-not ($Item -is [System.Collections.IDictionary])) {
      Add-Issue "$Label entries must be objects."
      return
    }

    if (-not $Item.Contains("kind") -or -not (Test-StringValue $Item["kind"])) {
      Add-Issue "$Label.kind must be a non-empty string."
      return
    }

    $kind = [string]$Item["kind"]
    $validKinds = @("notice-report", "update-runtime-config", "default-theme", "metadata-file", "updater-helper", "bundled-theme", "theme-resource")
    if ($kind -notin $validKinds) {
      Add-Issue "$Label.kind must be one of: $([string]::Join(', ', $validKinds))."
    }

    if ($Item.Contains("name") -and -not (Test-StringValue $Item["name"])) {
      Add-Issue "$Label.name must be a non-empty string when present."
    }

    if ($Item.Contains("value") -and -not (Test-StringValue $Item["value"])) {
      Add-Issue "$Label.value must be a non-empty string when present."
    }

    if ($Item.Contains("path") -and -not (Test-StringValue $Item["path"])) {
      Add-Issue "$Label.path must be a non-empty string when present."
    }

    if ($Item.Contains("theme") -and -not (Test-StringValue $Item["theme"])) {
      Add-Issue "$Label.theme must be a non-empty string when present."
    }

    if ($kind -eq "metadata-file" -and (-not $Item.Contains("path") -or -not (Test-StringValue $Item["path"]))) {
      Add-Issue "$Label.path is required when $Label.kind is metadata-file."
    }

    if ($kind -eq "bundled-theme" -and (-not $Item.Contains("name") -or -not (Test-StringValue $Item["name"]))) {
      Add-Issue "$Label.name is required when $Label.kind is bundled-theme."
    }

    if ($kind -eq "theme-resource") {
      if (-not $Item.Contains("theme") -or -not (Test-StringValue $Item["theme"])) {
        Add-Issue "$Label.theme is required when $Label.kind is theme-resource."
      }
      if (-not $Item.Contains("path") -or -not (Test-StringValue $Item["path"])) {
        Add-Issue "$Label.path is required when $Label.kind is theme-resource."
      }
    }
  }

  function Test-PackageContractSection {
    param(
      [AllowNull()]
      [object]$Section,
      [string]$Label
    )

    if ($null -eq $Section) {
      return
    }

    if (-not ($Section -is [System.Collections.IDictionary])) {
      Add-Issue "$Label must be an object when present."
      return
    }

    if ($Section.Contains("requiredPaths")) {
      foreach ($path in @($Section["requiredPaths"])) {
        if (-not (Test-StringValue $path)) {
          Add-Issue "$Label.requiredPaths must contain non-empty strings."
        }
      }
    }

    if ($Section.Contains("requiredContent")) {
      $index = 0
      foreach ($item in @($Section["requiredContent"])) {
        Test-PackageContractContentItem -Item $item -Label ("{0}.requiredContent[{1}]" -f $Label, $index)
        $index += 1
      }
    }
  }

  if (-not $Manifest.Contains("schemaVersion")) {
    Add-Issue "Missing required value: schemaVersion"
  } elseif ($Manifest["schemaVersion"] -ne 1) {
    Add-Issue "Unsupported schemaVersion '$($Manifest["schemaVersion"])'. Expected 1."
  }

  if ($Manifest.Contains("profiles")) {
    foreach ($profile in @($Manifest["profiles"])) {
      if (-not (($profile -is [string]) -and (-not [string]::IsNullOrWhiteSpace($profile)))) {
        Add-Issue "Manifest profiles must contain non-empty strings."
      }
    }
  }

  $package = Require-Object -Parent $Manifest -Key "package" -Label "package"
  if ($package) {
    Require-String -Parent $package -Key "id" -Label "package.id"
    Require-String -Parent $package -Key "name" -Label "package.name"
    Require-String -Parent $package -Key "version" -Label "package.version"
    Require-String -Parent $package -Key "manufacturer" -Label "package.manufacturer"
  }

  $pipeline = Require-Object -Parent $Manifest -Key "pipeline" -Label "pipeline"
  if ($pipeline) {
    Require-String -Parent $pipeline -Key "workingDirectory" -Label "pipeline.workingDirectory"
    $shell = Require-Object -Parent $pipeline -Key "shell" -Label "pipeline.shell"
    if ($shell) {
      Require-String -Parent $shell -Key "kind" -Label "pipeline.shell.kind"
    }

    $build = Require-Object -Parent $pipeline -Key "build" -Label "pipeline.build"
    if ($build) {
      Require-String -Parent $build -Key "command" -Label "pipeline.build.command"
    }

    $stage = Require-Object -Parent $pipeline -Key "stage" -Label "pipeline.stage"
    if ($stage) {
      Require-String -Parent $stage -Key "command" -Label "pipeline.stage.command"
      Require-String -Parent $stage -Key "outputRoot" -Label "pipeline.stage.outputRoot"
    }
  }

  $payload = Require-Object -Parent $Manifest -Key "payload" -Label "payload"
  if ($payload) {
    if (-not $payload.Contains("layoutVersion")) {
      Add-Issue "Missing required value: payload.layoutVersion"
    } elseif ($payload["layoutVersion"] -ne 1) {
      Add-Issue "Unsupported payload.layoutVersion '$($payload["layoutVersion"])'. Expected 1."
    }

    Require-String -Parent $payload -Key "stageRoot" -Label "payload.stageRoot"
    Require-String -Parent $payload -Key "appRoot" -Label "payload.appRoot"
    Require-String -Parent $payload -Key "runtimeRoot" -Label "payload.runtimeRoot"
    Require-String -Parent $payload -Key "metadataRoot" -Label "payload.metadataRoot"
  }

  $launch = Require-Object -Parent $Manifest -Key "launch" -Label "launch"
  if ($launch) {
    Require-String -Parent $launch -Key "entryRelativePath" -Label "launch.entryRelativePath"
    Require-String -Parent $launch -Key "workingDirectory" -Label "launch.workingDirectory"
    if ($launch.Contains("env")) {
      if (-not ($launch["env"] -is [System.Collections.IDictionary])) {
        Add-Issue "launch.env must be an object when present."
      } else {
        foreach ($key in $launch["env"].Keys) {
          Test-LaunchEnvEntry -Key ([string]$key) -Value $launch["env"][$key] -Label "launch.env"
        }
      }
    }
  }

  $outputs = Require-Object -Parent $Manifest -Key "outputs" -Label "outputs"
  if ($outputs) {
    foreach ($key in @("root", "packageRoot", "logRoot", "tempRoot", "validationRoot")) {
      Require-String -Parent $outputs -Key $key -Label ("outputs." + $key)
    }
  }

  if ($Manifest.Contains("hostDependencies")) {
    if (-not ($Manifest["hostDependencies"] -is [System.Collections.IDictionary])) {
      Add-Issue "hostDependencies must be an object when present."
    } else {
      $hostDependencies = $Manifest["hostDependencies"]
      foreach ($platform in @("windows", "linux")) {
        if (-not $hostDependencies.Contains($platform)) {
          continue
        }

        if (-not ($hostDependencies[$platform] -is [System.Collections.IDictionary])) {
          Add-Issue "hostDependencies.$platform must be an object when present."
          continue
        }

        $platformConfig = $hostDependencies[$platform]
        $listKey = $(if ($platform -eq "windows") { "msys2Packages" } else { "aptPackages" })
        if ($platformConfig.Contains($listKey)) {
          foreach ($packageName in @($platformConfig[$listKey])) {
            if (-not (($packageName -is [string]) -and (-not [string]::IsNullOrWhiteSpace([string]$packageName)))) {
              Add-Issue "hostDependencies.$platform.$listKey must contain non-empty strings."
            }
          }
        }
      }
    }
  }

  if ($Manifest.Contains("themeInputs")) {
    if (-not ($Manifest["themeInputs"] -is [System.Collections.IEnumerable]) -or ($Manifest["themeInputs"] -is [string])) {
      Add-Issue "themeInputs must be an array when present."
    } else {
      $themeIndex = 0
      $defaultByPlatform = @{}
      foreach ($themeInput in @($Manifest["themeInputs"])) {
        $label = "themeInputs[$themeIndex]"
        if (-not ($themeInput -is [System.Collections.IDictionary])) {
          Add-Issue "$label must be an object."
          $themeIndex += 1
          continue
        }

        if (-not $themeInput.Contains("name") -or -not (Test-StringValue $themeInput["name"])) {
          Add-Issue "$label.name must be a non-empty string."
        }

        $hasRepo = $themeInput.Contains("repo") -and (Test-StringValue $themeInput["repo"])
        $hasWorkspacePath = $themeInput.Contains("workspacePath") -and (Test-StringValue $themeInput["workspacePath"])
        if (-not $hasRepo -and -not $hasWorkspacePath) {
          Add-Issue "$label must declare either repo or workspacePath."
        }

        if ($themeInput.Contains("repo") -and -not (Test-StringValue $themeInput["repo"])) {
          Add-Issue "$label.repo must be a non-empty string when present."
        }
        if ($themeInput.Contains("ref") -and -not (Test-StringValue $themeInput["ref"])) {
          Add-Issue "$label.ref must be a non-empty string when present."
        }
        if ($themeInput.Contains("workspacePath") -and -not (Test-StringValue $themeInput["workspacePath"])) {
          Add-Issue "$label.workspacePath must be a non-empty string when present."
        }
        if ($themeInput.Contains("sourceSubdirectory")) {
          $subdirectoryProblem = Get-GpThemeSourceSubdirectoryProblem -Value $themeInput["sourceSubdirectory"]
          if ($subdirectoryProblem) {
            Add-Issue "$label.sourceSubdirectory $subdirectoryProblem"
          }
        }
        if (-not $themeInput.Contains("required") -or -not ($themeInput["required"] -is [bool])) {
          Add-Issue "$label.required must be a boolean."
        }
        if ($themeInput.Contains("default") -and -not ($themeInput["default"] -is [bool])) {
          Add-Issue "$label.default must be a boolean when present."
        }

        if (-not $themeInput.Contains("platforms")) {
          Add-Issue "$label.platforms must contain at least one platform."
        } else {
          $platformValues = @($themeInput["platforms"])
          if ($platformValues.Count -eq 0) {
            Add-Issue "$label.platforms must contain at least one platform."
          }
          foreach ($platformValue in $platformValues) {
            if (-not (Test-StringValue $platformValue)) {
              Add-Issue "$label.platforms must contain non-empty strings."
              continue
            }
            if ([string]$platformValue -notin @("windows", "linux", "msi", "appimage")) {
              Add-Issue "$label.platforms entries must be one of: windows, linux, msi, appimage."
            }
            if ($themeInput.Contains("default") -and $themeInput["default"]) {
              $platformKey = [string]$platformValue
              if ($defaultByPlatform.ContainsKey($platformKey)) {
                Add-Issue ("Only one default theme input may apply to platform '{0}'." -f $platformKey)
              } else {
                $defaultByPlatform[$platformKey] = [string]$themeInput["name"]
              }
            }
          }
        }

        if ($themeInput.Contains("licenses")) {
          if (-not ($themeInput["licenses"] -is [System.Collections.IEnumerable]) -or ($themeInput["licenses"] -is [string]) -or ($themeInput["licenses"] -is [System.Collections.IDictionary])) {
            Add-Issue "$label.licenses must be an array when present."
          } else {
            $licenseIndex = 0
            $licenseFileNames = @{}
            foreach ($licenseEntry in @($themeInput["licenses"])) {
              $licenseLabel = "$label.licenses[$licenseIndex]"
              if (-not ($licenseEntry -is [System.Collections.IDictionary])) {
                Add-Issue "$licenseLabel must be an object."
              } else {
                if (-not $licenseEntry.Contains("file") -or -not (Test-StringValue $licenseEntry["file"])) {
                  Add-Issue "$licenseLabel.file must be a non-empty string."
                } else {
                  $licenseFileProblem = Get-GpThemeLicenseFileProblem -File ([string]$licenseEntry["file"])
                  if ($null -ne $licenseFileProblem) {
                    Add-Issue "$licenseLabel.file $licenseFileProblem"
                  } else {
                    $licenseFileName = [System.IO.Path]::GetFileName(((([string]$licenseEntry["file"]) -replace "\\", "/")))
                    if ($licenseFileNames.ContainsKey($licenseFileName.ToLowerInvariant())) {
                      Add-Issue "$licenseLabel.file has the same file name as another of this theme's licenses ($licenseFileName); they would overwrite each other."
                    }
                    $licenseFileNames[$licenseFileName.ToLowerInvariant()] = $true
                  }
                }
                foreach ($licenseKey in @("name", "license")) {
                  if ($licenseEntry.Contains($licenseKey) -and -not (Test-StringValue $licenseEntry[$licenseKey])) {
                    Add-Issue "$licenseLabel.$licenseKey must be a non-empty string when present."
                  }
                }
                foreach ($licenseKey in @($licenseEntry.Keys)) {
                  if ([string]$licenseKey -notin @("file", "name", "license")) {
                    Add-Issue "$licenseLabel has an unknown key '$licenseKey' (allowed: file, name, license)."
                  }
                }
              }
              $licenseIndex += 1
            }
          }
        }

        if ($themeInput.Contains("build")) {
          if (-not ($themeInput["build"] -is [System.Collections.IDictionary])) {
            Add-Issue "$label.build must be an object when present."
          } else {
            $build = $themeInput["build"]
            foreach ($buildKey in @("command", "installCommand")) {
              if ($build.Contains($buildKey) -and -not (Test-StringValue $build[$buildKey])) {
                Add-Issue "$label.build.$buildKey must be a non-empty string when present."
              }
            }
            if ($build.Contains("environment")) {
              if (-not ($build["environment"] -is [System.Collections.IDictionary])) {
                Add-Issue "$label.build.environment must be an object when present."
              } else {
                foreach ($environmentKey in @($build["environment"].Keys)) {
                  if (-not (Test-StringValue $environmentKey) -or -not ($build["environment"][$environmentKey] -is [string])) {
                    Add-Issue "$label.build.environment entries must be string keys and string values."
                  }
                }
              }
            }
          }
        }

        $themeIndex += 1
      }
    }
  }

  if ($Manifest.Contains("packagedDefaults")) {
    if (-not ($Manifest["packagedDefaults"] -is [System.Collections.IDictionary])) {
      Add-Issue "packagedDefaults must be an object when present."
    } else {
      $packagedDefaults = $Manifest["packagedDefaults"]
      if ($packagedDefaults.Contains("defaultTheme") -and -not (Test-StringValue $packagedDefaults["defaultTheme"])) {
        Add-Issue "packagedDefaults.defaultTheme must be a non-empty string when present."
      }

      if ($packagedDefaults.Contains("defaultTheme") -and (Test-StringValue $packagedDefaults["defaultTheme"])) {
        $launchEnv = if ($Manifest.Contains("launch") -and ($Manifest["launch"] -is [System.Collections.IDictionary]) -and $Manifest["launch"].Contains("env") -and ($Manifest["launch"]["env"] -is [System.Collections.IDictionary])) {
          $Manifest["launch"]["env"]
        } else {
          @{}
        }

        if ($launchEnv.Contains("GSTheme")) {
          $declaredThemeValue = $null
          $declaredThemePolicy = "override"
          $themeEntry = $launchEnv["GSTheme"]
          if ($themeEntry -is [System.Collections.IDictionary]) {
            if ($themeEntry.Contains("value")) {
              $declaredThemeValue = [string]$themeEntry["value"]
            }
            if ($themeEntry.Contains("policy") -and (Test-StringValue $themeEntry["policy"])) {
              $declaredThemePolicy = [string]$themeEntry["policy"]
            }
          } elseif ($themeEntry -is [string]) {
            $declaredThemeValue = [string]$themeEntry
          }

          if ($declaredThemeValue -ne [string]$packagedDefaults["defaultTheme"]) {
            Add-Issue "packagedDefaults.defaultTheme must match launch.env.GSTheme when both are present."
          }
          if ($declaredThemePolicy -ne "ifUnset") {
            Add-Issue "launch.env.GSTheme.policy must be 'ifUnset' when packagedDefaults.defaultTheme is declared."
          }
        }
      }

      if ($packagedDefaults.Contains("appDomain")) {
        if (-not ($packagedDefaults["appDomain"] -is [System.Collections.IDictionary])) {
          Add-Issue "packagedDefaults.appDomain must be an object when present."
        } else {
          $appDomain = $packagedDefaults["appDomain"]
          if ($appDomain.Contains("domain") -and -not (Test-StringValue $appDomain["domain"])) {
            Add-Issue "packagedDefaults.appDomain.domain must be a non-empty string when present."
          }

          if (-not $appDomain.Contains("values")) {
            Add-Issue "packagedDefaults.appDomain.values must be present when packagedDefaults.appDomain is declared."
          } elseif (-not ($appDomain["values"] -is [System.Collections.IDictionary])) {
            Add-Issue "packagedDefaults.appDomain.values must be an object."
          } elseif (@($appDomain["values"].Keys).Count -eq 0) {
            Add-Issue "packagedDefaults.appDomain.values must contain at least one key."
          } else {
            foreach ($key in @($appDomain["values"].Keys)) {
              if (-not (Test-StringValue $key)) {
                Add-Issue "packagedDefaults.appDomain.values keys must be non-empty strings."
                continue
              }

              if ([string]$key -eq "GSTheme") {
                Add-Issue "packagedDefaults.appDomain.values.GSTheme is not supported; use packagedDefaults.defaultTheme instead."
                continue
              }

              $value = $appDomain["values"][$key]
              $supported = ($value -is [string]) -or
                ($value -is [bool]) -or
                ($value -is [byte]) -or
                ($value -is [sbyte]) -or
                ($value -is [int16]) -or
                ($value -is [uint16]) -or
                ($value -is [int32]) -or
                ($value -is [uint32]) -or
                ($value -is [int64]) -or
                ($value -is [uint64]) -or
                ($value -is [single]) -or
                ($value -is [double]) -or
                ($value -is [decimal])
              if (-not $supported) {
                Add-Issue ("packagedDefaults.appDomain.values.{0} must be a string, boolean, integer, or number." -f [string]$key)
              }
            }
          }
        }
      }
    }
  }

  $resolvedDefaultTheme = $null
  if ($Manifest.Contains("packagedDefaults") -and ($Manifest["packagedDefaults"] -is [System.Collections.IDictionary]) -and
      $Manifest["packagedDefaults"].Contains("defaultTheme") -and (Test-StringValue $Manifest["packagedDefaults"]["defaultTheme"])) {
    $resolvedDefaultTheme = [string]$Manifest["packagedDefaults"]["defaultTheme"]
  }
  if (-not [string]::IsNullOrWhiteSpace($resolvedDefaultTheme) -and $Manifest.Contains("themeInputs")) {
    # A theme input marked default conflicts only when it is for a platform
    # the default theme is for (every platform, when that isn't a theme input).
    $allThemeInputs = @(Get-GpThemeInputs -Manifest $Manifest)
    $resolvedThemePlatforms = @(
      $allThemeInputs | Where-Object { [string]$_.Name -eq $resolvedDefaultTheme } |
        ForEach-Object { Get-GpThemeInputTargetPlatforms -ThemeInput $_ }
    )
    foreach ($themeDefault in @($allThemeInputs | Where-Object { $_.Default })) {
      if ([string]$themeDefault.Name -eq $resolvedDefaultTheme) {
        continue
      }
      $overlaps = $resolvedThemePlatforms.Count -eq 0 -or
        @(Get-GpThemeInputTargetPlatforms -ThemeInput $themeDefault | Where-Object { $_ -in $resolvedThemePlatforms }).Count -gt 0
      if ($overlaps) {
        Add-Issue "packagedDefaults.defaultTheme must match the default theme input when both are present."
      }
    }

    $declaredThemeNames = @(Get-GpThemeInputs -Manifest $Manifest | ForEach-Object { [string]$_.Name } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
    $hasDeclaredDefaultTheme = $resolvedDefaultTheme -in $declaredThemeNames
    if (-not $hasDeclaredDefaultTheme) {
      $stageRoot = if ($Manifest.Contains("payload") -and ($Manifest["payload"] -is [System.Collections.IDictionary]) -and $Manifest["payload"].Contains("stageRoot") -and (Test-StringValue $Manifest["payload"]["stageRoot"])) {
        Resolve-GpPathRelativeToBase -BasePath (Get-Location).Path -Path ([string]$Manifest["payload"]["stageRoot"])
      } else {
        $null
      }
      $stagedThemePresent = $false
      if (-not [string]::IsNullOrWhiteSpace($stageRoot)) {
        foreach ($candidate in @(Get-GpBundledThemeCandidatePaths -ThemeName $resolvedDefaultTheme -Manifest $Manifest)) {
          if (Test-Path (Resolve-GpPathRelativeToBase -BasePath $stageRoot -Path $candidate)) {
            $stagedThemePresent = $true
            break
          }
        }
      }
      if (-not $stagedThemePresent) {
        Add-Issue "packagedDefaults.defaultTheme must name a declared themeInputs entry or an already staged bundled theme."
      }
    }
  }

  $validation = Require-Object -Parent $Manifest -Key "validation" -Label "validation"
  if ($validation) {
    $smoke = Require-Object -Parent $validation -Key "smoke" -Label "validation.smoke"
    if ($smoke) {
      Require-Boolean -Parent $smoke -Key "enabled" -Label "validation.smoke.enabled"
      Require-String -Parent $smoke -Key "kind" -Label "validation.smoke.kind"
    }

    $logs = Require-Object -Parent $validation -Key "logs" -Label "validation.logs"
    if ($logs) {
      Require-Boolean -Parent $logs -Key "retainOnSuccess" -Label "validation.logs.retainOnSuccess"
    }

    Test-PackageContractSection -Section $(if ($validation.Contains("packageContract")) { $validation["packageContract"] } else { $null }) -Label "validation.packageContract"
    Test-PackageContractSection -Section $(if ($validation.Contains("installedResult")) { $validation["installedResult"] } else { $null }) -Label "validation.installedResult"
  }

  if ($Manifest.Contains("validation") -and ($Manifest["validation"] -is [System.Collections.IDictionary]) -and $Manifest["validation"].Contains("fetchesHttps") -and -not ($Manifest["validation"]["fetchesHttps"] -is [bool])) {
    Add-Issue "validation.fetchesHttps must be a boolean when present."
  }

  if ($Manifest.Contains("updates")) {
    if (-not ($Manifest["updates"] -is [System.Collections.IDictionary])) {
      Add-Issue "updates must be an object when present."
    } else {
      $updates = $Manifest["updates"]

      if ($updates.Contains("enabled") -and -not ($updates["enabled"] -is [bool])) {
        Add-Issue "updates.enabled must be a boolean when present."
      }

      if ($updates.Contains("provider")) {
        if (-not (Test-StringValue $updates["provider"])) {
          Add-Issue "updates.provider must be a non-empty string when present."
        } elseif ([string]$updates["provider"] -notin @("github-release-feed", "static-https-feed")) {
          Add-Issue "updates.provider must be 'github-release-feed' or 'static-https-feed' when present."
        }
      }

      if ($updates.Contains("channel") -and -not (Test-StringValue $updates["channel"])) {
        Add-Issue "updates.channel must be a non-empty string when present."
      }

      if ($updates.Contains("feedUrl") -and ($updates["feedUrl"] -ne $null) -and (-not ($updates["feedUrl"] -is [string]))) {
        Add-Issue "updates.feedUrl must be a string when present."
      }

      if ($updates.Contains("minimumCheckIntervalHours") -and (-not (Test-IntegerAtLeast -Value $updates["minimumCheckIntervalHours"] -Minimum 1))) {
        Add-Issue "updates.minimumCheckIntervalHours must be an integer greater than or equal to 1."
      }

      if ($updates.Contains("startupDelaySeconds") -and (-not (Test-IntegerAtLeast -Value $updates["startupDelaySeconds"] -Minimum 0))) {
        Add-Issue "updates.startupDelaySeconds must be an integer greater than or equal to 0."
      }

      if (($updates.Contains("enabled") -and $updates["enabled"] -eq $true) -and (-not $updates.Contains("publicEDKey") -or -not (Test-StringValue $updates["publicEDKey"]))) {
        Add-Issue "updates.publicEDKey is required when updates.enabled is true: the updater refuses any update it can't verify. Generate an Ed25519 key pair, put the base64 public key here, and sign each release's assets (see docs/update-feed-contract.md)."
      } elseif ($updates.Contains("publicEDKey") -and ($updates["publicEDKey"] -ne $null)) {
        $publicKeyBytes = $null
        if ($updates["publicEDKey"] -is [string]) {
          try { $publicKeyBytes = [Convert]::FromBase64String([string]$updates["publicEDKey"]) } catch { $publicKeyBytes = $null }
        }
        if ($null -eq $publicKeyBytes -or $publicKeyBytes.Length -ne 32) {
          Add-Issue "updates.publicEDKey must be a base64 Ed25519 public key (32 bytes) when present."
        } elseif ([string]$updates["publicEDKey"] -eq "Ll6BcPIwCiJWeu8fUhAG52rU62luKpZdTNsdJBfgxIs=") {
          # Its private seed is published in docs/update-feed-contract.md.
          Add-Issue "updates.publicEDKey is gnustep-packager's published test key, whose private half anyone can read. Generate a key pair of your own."
        }
      }

      if ($updates.Contains("github")) {
        if (-not ($updates["github"] -is [System.Collections.IDictionary])) {
          Add-Issue "updates.github must be an object when present."
        } else {
          $github = $updates["github"]
          foreach ($optionalKey in @("owner", "repo", "tagPattern", "releaseNotesUrlPattern")) {
            if ($github.Contains($optionalKey) -and ($github[$optionalKey] -ne $null) -and (-not ($github[$optionalKey] -is [string]))) {
              Add-Issue "updates.github.$optionalKey must be a string when present."
            }
          }
        }
      }

      if ($updates.Contains("static")) {
        if (-not ($updates["static"] -is [System.Collections.IDictionary])) {
          Add-Issue "updates.static must be an object when present."
        } else {
          foreach ($optionalKey in @("assetBaseUrl", "releaseNotesUrlPattern")) {
            $pattern = $updates["static"][$optionalKey]
            if ($null -eq $pattern -or (($pattern -is [string]) -and [string]::IsNullOrWhiteSpace($pattern))) {
              continue
            }
            if (-not ($pattern -is [string])) {
              Add-Issue "updates.static.$optionalKey must be a string when present."
              continue
            }
            $filled = $pattern -creplace '\{(name|version|packageId|backend|channel|tag)\}', 'x'
            if ($filled -match '[{}]') {
              Add-Issue "updates.static.$optionalKey has an unknown token. Known tokens: {name}, {version}, {packageId}, {backend}, {channel}, {tag}."
              continue
            }
            $problem = Get-GpStaticUrlProblem -Url $filled -AllowQuery:($optionalKey -eq "releaseNotesUrlPattern")
            if ($null -ne $problem) {
              Add-Issue "updates.static.$optionalKey $problem"
            }
          }
        }
      }
    }
  }

  if ($Manifest.Contains("backends") -and ($Manifest["backends"] -is [System.Collections.IDictionary])) {
    $backends = $Manifest["backends"]

    if ($backends.Contains("msi") -and ($backends["msi"] -is [System.Collections.IDictionary])) {
      $msi = $backends["msi"]
      if ($msi.Contains("enabled") -and $msi["enabled"]) {
        Require-String -Parent $msi -Key "upgradeCode" -Label "backends.msi.upgradeCode"
        Require-String -Parent $msi -Key "artifactNamePattern" -Label "backends.msi.artifactNamePattern"

        if ($msi.Contains("unresolvedDependencyPolicy")) {
          if (-not (Test-StringValue $msi["unresolvedDependencyPolicy"])) {
            Add-Issue "backends.msi.unresolvedDependencyPolicy must be a non-empty string when present."
          } elseif ([string]$msi["unresolvedDependencyPolicy"] -notin @("fail", "warn")) {
            Add-Issue "backends.msi.unresolvedDependencyPolicy must be one of: fail, warn."
          }
        }

        if ($msi.Contains("updates")) {
          if (-not ($msi["updates"] -is [System.Collections.IDictionary])) {
            Add-Issue "backends.msi.updates must be an object when present."
          } else {
            $msiUpdates = $msi["updates"]
            if ($msiUpdates.Contains("feedUrl") -and ($msiUpdates["feedUrl"] -ne $null) -and (-not ($msiUpdates["feedUrl"] -is [string]))) {
              Add-Issue "backends.msi.updates.feedUrl must be a string when present."
            }
          }
        }
      }
    }

    if ($backends.Contains("appimage") -and ($backends["appimage"] -is [System.Collections.IDictionary])) {
      $appimage = $backends["appimage"]
      if ($appimage.Contains("enabled") -and $appimage["enabled"]) {
        Require-String -Parent $appimage -Key "desktopEntryName" -Label "backends.appimage.desktopEntryName"
        Require-String -Parent $appimage -Key "iconRelativePath" -Label "backends.appimage.iconRelativePath"
        Require-String -Parent $appimage -Key "artifactNamePattern" -Label "backends.appimage.artifactNamePattern"
        if ($appimage.Contains("iconRelativePath") -and (Test-StringValue $appimage["iconRelativePath"])) {
          $iconRelativePath = [string]$appimage["iconRelativePath"]
          if (-not $iconRelativePath.EndsWith(".png", [System.StringComparison]::OrdinalIgnoreCase)) {
            Add-Issue "backends.appimage.iconRelativePath must point to a staged .png icon for AppImage packaging."
          }
        }

        if ($appimage.Contains("smoke")) {
          if (-not ($appimage["smoke"] -is [System.Collections.IDictionary])) {
            Add-Issue "backends.appimage.smoke must be an object when present."
          } else {
            $appimageSmoke = $appimage["smoke"]
            $validSmokeModes = @("launch-only", "open-file", "custom-arguments", "marker-file")

            if ($appimageSmoke.Contains("mode")) {
              if (-not (Test-StringValue $appimageSmoke["mode"])) {
                Add-Issue "backends.appimage.smoke.mode must be a non-empty string when present."
              } elseif ([string]$appimageSmoke["mode"] -notin $validSmokeModes) {
                Add-Issue "backends.appimage.smoke.mode must be one of: launch-only, open-file, custom-arguments, marker-file."
              } elseif (($appimageSmoke["mode"] -eq "open-file") -and (-not $appimageSmoke.Contains("documentStageRelativePath") -or -not (Test-StringValue $appimageSmoke["documentStageRelativePath"]))) {
                Add-Issue "backends.appimage.smoke.documentStageRelativePath is required when backends.appimage.smoke.mode is open-file."
              }
            }

            if ($appimageSmoke.Contains("startupSeconds")) {
              $startupSecondsValue = 0
              if (-not [int]::TryParse([string]$appimageSmoke["startupSeconds"], [ref]$startupSecondsValue) -or ($startupSecondsValue -lt 1)) {
                Add-Issue "backends.appimage.smoke.startupSeconds must be an integer greater than or equal to 1."
              }
            }
          }
        }

        if ($appimage.Contains("validation")) {
          if (-not ($appimage["validation"] -is [System.Collections.IDictionary])) {
            Add-Issue "backends.appimage.validation must be an object when present."
          } else {
            $appimageValidation = $appimage["validation"]
            if ($appimageValidation.Contains("runtimeClosure")) {
              if (-not (Test-StringValue $appimageValidation["runtimeClosure"])) {
                Add-Issue "backends.appimage.validation.runtimeClosure must be a non-empty string when present."
              } elseif ([string]$appimageValidation["runtimeClosure"] -notin @("strict", "off")) {
                Add-Issue "backends.appimage.validation.runtimeClosure must be one of: strict, off."
              }
            }
          }
        }

        if ($appimage.Contains("updates")) {
          if (-not ($appimage["updates"] -is [System.Collections.IDictionary])) {
            Add-Issue "backends.appimage.updates must be an object when present."
          } else {
            $appimageUpdates = $appimage["updates"]

            if ($appimageUpdates.Contains("feedUrl") -and ($appimageUpdates["feedUrl"] -ne $null) -and (-not ($appimageUpdates["feedUrl"] -is [string]))) {
              Add-Issue "backends.appimage.updates.feedUrl must be a string when present."
            }

            if ($appimageUpdates.Contains("embedUpdateInformation") -and -not ($appimageUpdates["embedUpdateInformation"] -is [bool])) {
              Add-Issue "backends.appimage.updates.embedUpdateInformation must be a boolean when present."
            }

            foreach ($optionalKey in @("updateInformation", "releaseSelector", "zsyncArtifactNamePattern")) {
              if ($appimageUpdates.Contains($optionalKey) -and ($appimageUpdates[$optionalKey] -ne $null) -and (-not ($appimageUpdates[$optionalKey] -is [string]))) {
                Add-Issue "backends.appimage.updates.$optionalKey must be a string when present."
              }
            }
          }
        }
      }
    }
  }

  if ($Manifest.Contains("platformOverrides")) {
    if (-not ($Manifest["platformOverrides"] -is [System.Collections.IDictionary])) {
      Add-Issue "platformOverrides must be an object when present."
    } else {
      foreach ($platformKey in @($Manifest["platformOverrides"].Keys)) {
        if ([string]$platformKey -notin @(Get-GpSupportedPlatforms)) {
          Add-Issue ("platformOverrides keys must be one of: {0}." -f [string]::Join(", ", @(Get-GpSupportedPlatforms)))
        } elseif (-not ($Manifest["platformOverrides"][$platformKey] -is [System.Collections.IDictionary])) {
          Add-Issue "platformOverrides.$platformKey must be an object."
        } else {
          foreach ($forbiddenKey in @("schemaVersion", "platformOverrides", "package")) {
            if ($Manifest["platformOverrides"][$platformKey].Contains($forbiddenKey)) {
              Add-Issue "platformOverrides.$platformKey must not override $forbiddenKey."
            }
          }
        }
      }
    }
  }

  if ($Manifest.Contains("backends") -and ($Manifest["backends"] -is [System.Collections.IDictionary]) -and
      $Manifest["backends"].Contains("dmg") -and ($Manifest["backends"]["dmg"] -is [System.Collections.IDictionary])) {
    $dmg = $Manifest["backends"]["dmg"]
    if ($dmg.Contains("enabled") -and $dmg["enabled"]) {
      Require-String -Parent $dmg -Key "artifactNamePattern" -Label "backends.dmg.artifactNamePattern"
      Require-String -Parent $dmg -Key "appBundleName" -Label "backends.dmg.appBundleName"
      if ($dmg.Contains("appBundleName") -and (Test-StringValue $dmg["appBundleName"]) -and
          -not ([string]$dmg["appBundleName"]).EndsWith(".app", [System.StringComparison]::OrdinalIgnoreCase)) {
        Add-Issue "backends.dmg.appBundleName must name a .app bundle."
      }
      if ($dmg.Contains("filesystem") -and ([string]$dmg["filesystem"] -notin @("APFS", "HFS+"))) {
        Add-Issue "backends.dmg.filesystem must be one of: APFS, HFS+."
      }
      if ($dmg.Contains("format") -and ([string]$dmg["format"] -notin @("UDZO", "ULFO"))) {
        Add-Issue "backends.dmg.format must be one of: UDZO, ULFO."
      }
      if ($dmg.Contains("finderLayout") -and ([string]$dmg["finderLayout"] -notin @("auto", "applescript", "off"))) {
        Add-Issue "backends.dmg.finderLayout must be one of: auto, applescript, off."
      }
      if ($dmg.Contains("signing") -and ($dmg["signing"] -is [System.Collections.IDictionary])) {
        $dmgSigning = $dmg["signing"]
        if ($dmgSigning.Contains("identity") -and -not (Test-StringValue $dmgSigning["identity"])) {
          Add-Issue "backends.dmg.signing.identity must be a non-empty string (use '-' for ad-hoc)."
        }
      }
      if ($dmg.Contains("notarization") -and ($dmg["notarization"] -is [System.Collections.IDictionary])) {
        $notarization = $dmg["notarization"]
        if ($notarization.Contains("enabled") -and $notarization["enabled"]) {
          if (-not $notarization.Contains("keychainProfileEnvVar") -or -not (Test-StringValue $notarization["keychainProfileEnvVar"])) {
            Add-Issue "backends.dmg.notarization.keychainProfileEnvVar must name an environment variable when notarization is enabled."
          } elseif ([string]$notarization["keychainProfileEnvVar"] -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') {
            Add-Issue "backends.dmg.notarization.keychainProfileEnvVar must be an environment variable name, not a value."
          }
        }
        $notarizationEnabled = $notarization.Contains("enabled") -and [bool]$notarization["enabled"]
        if ($notarization.Contains("required") -and [bool]$notarization["required"] -and -not $notarizationEnabled) {
          Add-Issue "backends.dmg.notarization.required is true, but notarization.enabled is not; a required notarization must be enabled."
        }
      }
      if ($dmg.Contains("smoke") -and ($dmg["smoke"] -is [System.Collections.IDictionary]) -and $dmg["smoke"].Contains("startupSeconds")) {
        if (-not (Test-IntegerAtLeast -Value $dmg["smoke"]["startupSeconds"] -Minimum 1)) {
          Add-Issue "backends.dmg.smoke.startupSeconds must be an integer greater than or equal to 1."
        }
      }
    }
  }

  if ($Manifest.Contains("updates") -and ($Manifest["updates"] -is [System.Collections.IDictionary])) {
    $updates = $Manifest["updates"]
    if ($updates.Contains("enabled") -and $updates["enabled"]) {
      $usesStaticProvider = $updates.Contains("provider") -and ([string]$updates["provider"] -eq "static-https-feed")
      $github = if ($updates.Contains("github") -and ($updates["github"] -is [System.Collections.IDictionary])) { $updates["github"] } else { $null }
      if ($usesStaticProvider) {
        $static = if ($updates.Contains("static") -and ($updates["static"] -is [System.Collections.IDictionary])) { $updates["static"] } else { @{} }
        if (-not (Test-StringValue $static["assetBaseUrl"])) {
          Add-Issue "Missing required string: updates.static.assetBaseUrl"
        } elseif (-not ([string]$static["assetBaseUrl"]).Contains("{version}") -and -not ([string]$static["assetBaseUrl"]).Contains("{tag}")) {
          Add-Issue "updates.static.assetBaseUrl must contain {version} or {tag}, so that a new release never replaces an older one's files."
        }
      } elseif ($null -eq $github) {
        Add-Issue "updates.github must be an object when updates.enabled is true."
      } else {
        foreach ($requiredKey in @("owner", "repo", "tagPattern")) {
          if (-not $github.Contains($requiredKey) -or -not (Test-StringValue $github[$requiredKey])) {
            Add-Issue "Missing required string: updates.github.$requiredKey"
          }
        }
      }

      $sharedFeedUrl = if ($updates.Contains("feedUrl") -and (Test-StringValue $updates["feedUrl"])) { [string]$updates["feedUrl"] } else { $null }
      foreach ($backendName in @(Get-GpEnabledBackends -Manifest $Manifest | Where-Object { Test-GpBackendEmitsUpdates -Backend $_ })) {
        $backendFeedUrl = $null
        if ($Manifest["backends"].Contains($backendName)) {
          $backendConfig = $Manifest["backends"][$backendName]
          if (($backendConfig -is [System.Collections.IDictionary]) -and $backendConfig.Contains("updates") -and ($backendConfig["updates"] -is [System.Collections.IDictionary])) {
            $backendUpdates = $backendConfig["updates"]
            if ($backendUpdates.Contains("feedUrl") -and (Test-StringValue $backendUpdates["feedUrl"])) {
              $backendFeedUrl = [string]$backendUpdates["feedUrl"]
            }
          }
        }

        if ([string]::IsNullOrWhiteSpace($backendFeedUrl) -and [string]::IsNullOrWhiteSpace($sharedFeedUrl)) {
          Add-Issue "A feed URL is required for backend '$backendName' when updates.enabled is true. Set updates.feedUrl or backends.$backendName.updates.feedUrl."
        } elseif ($usesStaticProvider) {
          $problem = Get-GpStaticUrlProblem -Url $(if ([string]::IsNullOrWhiteSpace($backendFeedUrl)) { $sharedFeedUrl } else { $backendFeedUrl })
          if ($null -ne $problem) {
            Add-Issue "The feed URL for backend '$backendName' $problem"
          }
        }
      }
    }
  }

  if ($Manifest.Contains("compliance")) {
    if (-not ($Manifest["compliance"] -is [System.Collections.IDictionary])) {
      Add-Issue "compliance must be an object when present."
    } else {
      $compliance = $Manifest["compliance"]
      if ($compliance.Contains("requireLicenseTexts") -and -not ($compliance["requireLicenseTexts"] -is [bool])) {
        Add-Issue "compliance.requireLicenseTexts must be true or false."
      }
      if ($compliance.Contains("runtimeNotices")) {
        foreach ($entry in @($compliance["runtimeNotices"])) {
          if (-not ($entry -is [System.Collections.IDictionary])) {
            Add-Issue "compliance.runtimeNotices entries must be objects."
            continue
          }

          if (-not $entry.Contains("name") -or -not (Test-StringValue $entry["name"])) {
            Add-Issue "Missing required string: compliance.runtimeNotices[].name"
          }

          foreach ($optionalKey in @("version", "license", "source", "homepage", "stageRelativePath")) {
            if ($entry.Contains($optionalKey) -and ($entry[$optionalKey] -ne $null) -and (-not ($entry[$optionalKey] -is [string]))) {
              Add-Issue "compliance.runtimeNotices[].$optionalKey must be a string when present."
            }
          }
        }
      }
    }
  }

  return [string[]]$issues.ToArray()
}

function Get-GpEnabledBackends {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest
  )

  $enabled = [System.Collections.Generic.List[string]]::new()

  if ($Manifest.Contains("backends") -and ($Manifest["backends"] -is [System.Collections.IDictionary])) {
    foreach ($backendName in @("msi", "appimage", "dmg")) {
      if ($Manifest["backends"].Contains($backendName)) {
        $backend = $Manifest["backends"][$backendName]
        if (($backend -is [System.Collections.IDictionary]) -and $backend.Contains("enabled") -and $backend["enabled"]) {
          $enabled.Add($backendName) | Out-Null
        }
      }
    }
  }

  return [string[]]$enabled.ToArray()
}

function Test-GpBackendEnabled {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest,
    [Parameter(Mandatory = $true)]
    [string]$Backend
  )

  return $Backend -in @(Get-GpEnabledBackends -Manifest $Manifest)
}

function Get-GpBackendRequiredPlatform {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Backend
  )

  switch ($Backend) {
    "msi" { return "windows" }
    "appimage" { return "linux" }
    "dmg" { return "macos" }
    default { return $null }
  }
}

function Get-GpBackendSupport {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Backend
  )

  $hostEnvironment = Get-GpHostEnvironment
  $requiredPlatform = Get-GpBackendRequiredPlatform -Backend $Backend
  $supported = [string]::IsNullOrWhiteSpace($requiredPlatform) -or ($requiredPlatform -eq $hostEnvironment.Platform)

  return [pscustomobject]@{
    Backend          = $Backend
    HostPlatform     = $hostEnvironment.Platform
    RequiredPlatform = $requiredPlatform
    Supported        = [bool]$supported
  }
}

function Resolve-GpManifestPath {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [string]$RelativePath
  )

  return Resolve-GpPathRelativeToBase -BasePath $Context.ManifestRoot -Path $RelativePath
}

function Resolve-GpStagePath {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [string]$RelativePath
  )

  $stageRoot = Resolve-GpManifestPath -Context $Context -RelativePath $Context.Manifest["payload"]["stageRoot"]
  return Resolve-GpPathRelativeToBase -BasePath $stageRoot -Path $RelativePath
}

function Resolve-GpBackendPath {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [string]$RelativePath,
    [Parameter(Mandatory = $true)]
    [string]$Backend
  )

  $nativePath = Resolve-GpStagePath -Context $Context -RelativePath $RelativePath
  switch ($Backend) {
    "msi" { return (Convert-GpNativePathToWindows -Path $nativePath) }
    "appimage" { return (Convert-GpNativePathToPosix -Path $nativePath) }
    "dmg" { return (Convert-GpNativePathToPosix -Path $nativePath) }
    default { return $nativePath }
  }
}

function Get-GpHostEnvironment {
  $platform = if ($IsWindows) {
    "windows"
  } elseif ($IsLinux) {
    "linux"
  } elseif ($IsMacOS) {
    "macos"
  } else {
    "unknown"
  }

  return [pscustomobject]@{
    Platform      = $platform
    PwshVersion   = $PSVersionTable.PSVersion.ToString()
    CurrentPath   = (Get-Location).Path
    ToolRoot      = Get-GpToolRoot
  }
}

# The manifest's compliance.runtimeNotices, and with -Backend also the
# licence files of the theme inputs that apply to that backend.
function Get-GpComplianceEntries {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest,
    [string]$Backend
  )

  $entries = [System.Collections.Generic.List[hashtable]]::new()
  if ($Manifest.Contains("compliance") -and ($Manifest["compliance"] -is [System.Collections.IDictionary])) {
    $compliance = $Manifest["compliance"]
    if ($compliance.Contains("runtimeNotices")) {
      foreach ($entry in @($compliance["runtimeNotices"])) {
        if ($entry -is [System.Collections.IDictionary]) {
          $entries.Add([hashtable](Copy-GpValue -Value $entry)) | Out-Null
        }
      }
    }
  }

  if (-not [string]::IsNullOrWhiteSpace($Backend)) {
    foreach ($entry in @(Get-GpThemeLicenseNoticeEntries -Manifest $Manifest -Backend $Backend)) {
      $entries.Add($entry) | Out-Null
    }
  }

  return [hashtable[]]@($entries.ToArray())
}

function Get-GpFileSha256 {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  if (-not (Test-Path $Path)) {
    return $null
  }

  return (Get-FileHash -Algorithm SHA256 -Path $Path).Hash.ToLowerInvariant()
}

function Get-GpPackageDisplayName {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest
  )

  $package = $Manifest["package"]
  if ($package.Contains("displayName") -and -not [string]::IsNullOrWhiteSpace([string]$package["displayName"])) {
    return [string]$package["displayName"]
  }

  return [string]$package["name"]
}

# The GNU build ID of an ELF file, as lowercase hex, or $null when the file
# is not ELF or has none. Read from the PT_NOTE segments, so it needs no
# readelf on the host.
function Get-GpElfBuildId {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  $stream = $null
  try {
    $stream = [System.IO.File]::OpenRead($Path)
    $reader = [System.IO.BinaryReader]::new($stream)
    $ident = $reader.ReadBytes(16)
    if ($ident.Length -lt 16 -or $ident[0] -ne 0x7F -or $ident[1] -ne 0x45 -or $ident[2] -ne 0x4C -or $ident[3] -ne 0x46) {
      return $null
    }
    $is64 = $ident[4] -eq 2
    $bigEndian = $ident[5] -eq 2

    $readAt = {
      param([long]$Offset, [int]$Size)
      $stream.Position = $Offset
      $bytes = $reader.ReadBytes($Size)
      if ($bytes.Length -ne $Size) {
        throw "truncated"
      }
      if ($bigEndian) {
        [array]::Reverse($bytes)
      }
      switch ($Size) {
        2 { return [long][System.BitConverter]::ToUInt16($bytes, 0) }
        4 { return [long][System.BitConverter]::ToUInt32($bytes, 0) }
        8 { return [long][System.BitConverter]::ToUInt64($bytes, 0) }
      }
    }

    $wordSize = if ($is64) { 8 } else { 4 }
    $programHeaderOffset = & $readAt $(if ($is64) { 0x20 } else { 0x1C }) $wordSize
    $programHeaderSize = & $readAt $(if ($is64) { 0x36 } else { 0x2A }) 2
    $programHeaderCount = & $readAt $(if ($is64) { 0x38 } else { 0x2C }) 2

    for ($index = 0; $index -lt $programHeaderCount; $index++) {
      $header = $programHeaderOffset + ($index * $programHeaderSize)
      if ((& $readAt $header 4) -ne 4) {
        continue
      }
      $segmentOffset = & $readAt ($header + $(if ($is64) { 0x08 } else { 0x04 })) $wordSize
      $segmentSize = & $readAt ($header + $(if ($is64) { 0x20 } else { 0x10 })) $wordSize
      $segmentAlign = & $readAt ($header + $(if ($is64) { 0x30 } else { 0x1C })) $wordSize
      $noteAlign = if ($segmentAlign -eq 8) { 8 } else { 4 }

      $position = $segmentOffset
      $end = $segmentOffset + $segmentSize
      while ($position + 12 -le $end) {
        $nameSize = & $readAt $position 4
        $descriptorSize = & $readAt ($position + 4) 4
        $noteType = & $readAt ($position + 8) 4
        $nameStart = $position + 12
        # The descriptor starts at the note's start plus the 12-byte header and
        # the name, rounded up to the segment's note alignment, as readelf reads it.
        $descriptorStart = $position + [long]([math]::Ceiling((12 + $nameSize) / $noteAlign) * $noteAlign)
        if ($noteType -eq 3 -and $nameSize -eq 4) {
          $stream.Position = $nameStart
          $name = $reader.ReadBytes(4)
          if ($name[0] -eq 0x47 -and $name[1] -eq 0x4E -and $name[2] -eq 0x55 -and $name[3] -eq 0) {
            $stream.Position = $descriptorStart
            return (-join ($reader.ReadBytes([int]$descriptorSize) | ForEach-Object { $_.ToString("x2") }))
          }
        }
        $position = $descriptorStart + [long]([math]::Ceiling($descriptorSize / $noteAlign) * $noteAlign)
      }
    }
  } catch {
    return $null
  } finally {
    if ($null -ne $stream) {
      $stream.Dispose()
    }
  }

  return $null
}

# What an ELF file declares to the dynamic loader: its SONAME ($null without
# one) and its NEEDED entries, in the file's order. $null when the file is not
# ELF, has no dynamic section, or can't be read. Read from PT_DYNAMIC, so it
# needs no readelf on the host. This says nothing about which files the loader
# picks at run time.
function Get-GpElfDynamicNames {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  $stream = $null
  try {
    $stream = [System.IO.File]::OpenRead($Path)
    $reader = [System.IO.BinaryReader]::new($stream)
    $ident = $reader.ReadBytes(16)
    if ($ident.Length -lt 16 -or $ident[0] -ne 0x7F -or $ident[1] -ne 0x45 -or $ident[2] -ne 0x4C -or $ident[3] -ne 0x46) {
      return $null
    }
    $is64 = $ident[4] -eq 2
    $bigEndian = $ident[5] -eq 2

    $readAt = {
      param([long]$Offset, [int]$Size)
      $stream.Position = $Offset
      $bytes = $reader.ReadBytes($Size)
      if ($bytes.Length -ne $Size) {
        throw "truncated"
      }
      if ($bigEndian) {
        [array]::Reverse($bytes)
      }
      switch ($Size) {
        2 { return [long][System.BitConverter]::ToUInt16($bytes, 0) }
        4 { return [long][System.BitConverter]::ToUInt32($bytes, 0) }
        8 { return [System.BitConverter]::ToInt64($bytes, 0) }
      }
    }

    $wordSize = if ($is64) { 8 } else { 4 }
    $programHeaderOffset = & $readAt $(if ($is64) { 0x20 } else { 0x1C }) $wordSize
    $programHeaderSize = & $readAt $(if ($is64) { 0x36 } else { 0x2A }) 2
    $programHeaderCount = & $readAt $(if ($is64) { 0x38 } else { 0x2C }) 2

    $loads = [System.Collections.Generic.List[psobject]]::new()
    $dynamic = $null
    for ($index = 0; $index -lt $programHeaderCount; $index++) {
      $header = $programHeaderOffset + ($index * $programHeaderSize)
      $type = & $readAt $header 4
      if ($type -ne 1 -and $type -ne 2) {
        continue
      }
      $segment = [pscustomobject]@{
        Offset = & $readAt ($header + $(if ($is64) { 0x08 } else { 0x04 })) $wordSize
        Address = & $readAt ($header + $(if ($is64) { 0x10 } else { 0x08 })) $wordSize
        Size = & $readAt ($header + $(if ($is64) { 0x20 } else { 0x10 })) $wordSize
      }
      if ($type -eq 1) {
        $loads.Add($segment) | Out-Null
      } else {
        $dynamic = $segment
      }
    }
    if ($null -eq $dynamic) {
      return $null
    }

    $neededOffsets = [System.Collections.Generic.List[long]]::new()
    $sonameOffset = $null
    $stringAddress = $null
    $stringSize = $null
    for ($position = $dynamic.Offset; $position + (2 * $wordSize) -le $dynamic.Offset + $dynamic.Size; $position += 2 * $wordSize) {
      $tag = & $readAt $position $wordSize
      if ($tag -eq 0) {
        break
      }
      if ($tag -notin @(1, 5, 10, 14)) {
        continue
      }
      $value = & $readAt ($position + $wordSize) $wordSize
      switch ($tag) {
        1 { $neededOffsets.Add($value) | Out-Null }
        5 { $stringAddress = $value }
        10 { $stringSize = $value }
        14 { $sonameOffset = $value }
      }
    }
    if ($null -eq $stringAddress -or $null -eq $stringSize) {
      return $null
    }

    # DT_STRTAB is an address in memory; the PT_LOAD that covers it says where
    # that is in the file.
    $stringLoad = $loads | Where-Object { $stringAddress -ge $_.Address -and $stringAddress -lt $_.Address + $_.Size } | Select-Object -First 1
    if ($null -eq $stringLoad) {
      return $null
    }
    $stringOffset = $stringLoad.Offset + ($stringAddress - $stringLoad.Address)

    $readName = {
      param([long]$Offset)
      if ($Offset -lt 0 -or $Offset -ge $stringSize) {
        throw "outside the string table"
      }
      $stream.Position = $stringOffset + $Offset
      $bytes = $reader.ReadBytes([int][math]::Min(4096, $stringSize - $Offset))
      $end = [array]::IndexOf($bytes, [byte]0)
      if ($end -lt 0) {
        throw "unterminated name"
      }
      # A library linked by path, with no SONAME of its own, is recorded with
      # that path. Keep only its file name: it can be a build machine path.
      return ([System.Text.Encoding]::UTF8.GetString($bytes, 0, $end) -split '/')[-1]
    }

    $needed = [System.Collections.Generic.List[string]]::new()
    foreach ($offset in $neededOffsets) {
      $needed.Add((& $readName $offset)) | Out-Null
    }
    return [ordered]@{
      soname = $(if ($null -ne $sonameOffset) { & $readName $sonameOffset } else { $null })
      needed = [string[]]$needed.ToArray()
    }
  } catch {
    return $null
  } finally {
    if ($null -ne $stream) {
      $stream.Dispose()
    }
  }
}

# The LC_UUID of each architecture in a Mach-O file, thin or universal, as
# [ordered]@{ arch; uuid } with the UUID in the uppercase 8-4-4-4-12 form
# `dwarfdump --uuid` prints. $null when the file is not Mach-O or no slice
# has a UUID. Parsed directly, so it needs no otool or dwarfdump on the host.
function Get-GpMachOUuids {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  $stream = $null
  try {
    $stream = [System.IO.File]::OpenRead($Path)
    $reader = [System.IO.BinaryReader]::new($stream)
    $length = $stream.Length

    $readUInt = {
      param([long]$Offset, [int]$Size, [bool]$BigEndian)
      if ($Offset -lt 0 -or ($Offset + $Size) -gt $length) {
        throw "truncated"
      }
      $stream.Position = $Offset
      $bytes = $reader.ReadBytes($Size)
      if ($BigEndian) {
        [array]::Reverse($bytes)
      }
      if ($Size -eq 8) {
        return [long][System.BitConverter]::ToUInt64($bytes, 0)
      }
      return [long][System.BitConverter]::ToUInt32($bytes, 0)
    }

    $archName = {
      param([long]$CpuType, [long]$CpuSubtype)
      $subtype = $CpuSubtype -band 0x00FFFFFF
      switch ($CpuType) {
        0x00000007 { return "i386" }
        0x01000007 { return $(if ($subtype -eq 8) { "x86_64h" } else { "x86_64" }) }
        0x0000000C { return "arm" }
        0x0100000C { return $(if ($subtype -eq 2) { "arm64e" } else { "arm64" }) }
        0x0200000C { return "arm64_32" }
        0x00000012 { return "ppc" }
        0x01000012 { return "ppc64" }
        default { return ("cputype-0x{0:x}" -f $CpuType) }
      }
    }

    # One thin Mach-O image at $Base: its architecture and LC_UUID, or $null
    # when the bytes there are not a Mach-O header.
    $readSlice = {
      param([long]$Base, [long]$SliceEnd)
      $magic = & $readUInt $Base 4 $false
      switch ($magic) {
        0xFEEDFACEL { $is64 = $false; $bigEndian = $false }
        0xFEEDFACFL { $is64 = $true; $bigEndian = $false }
        0xCEFAEDFEL { $is64 = $false; $bigEndian = $true }
        0xCFFAEDFEL { $is64 = $true; $bigEndian = $true }
        default { return $null }
      }
      $cpuType = & $readUInt ($Base + 4) 4 $bigEndian
      $cpuSubtype = & $readUInt ($Base + 8) 4 $bigEndian
      $commandCount = & $readUInt ($Base + 16) 4 $bigEndian
      $position = $Base + $(if ($is64) { 32 } else { 28 })
      $uuid = $null
      for ($index = 0; $index -lt $commandCount -and $position + 8 -le $SliceEnd; $index++) {
        $command = & $readUInt $position 4 $bigEndian
        $commandSize = & $readUInt ($position + 4) 4 $bigEndian
        if ($commandSize -lt 8) {
          break
        }
        # LC_UUID: cmd, cmdsize, then 16 bytes.
        if ($command -eq 0x1B -and $commandSize -ge 24 -and $position + 24 -le $SliceEnd) {
          $stream.Position = $position + 8
          $hex = -join ($reader.ReadBytes(16) | ForEach-Object { $_.ToString("X2") })
          $uuid = "{0}-{1}-{2}-{3}-{4}" -f $hex.Substring(0, 8), $hex.Substring(8, 4), $hex.Substring(12, 4), $hex.Substring(16, 4), $hex.Substring(20, 12)
          break
        }
        $position += $commandSize
      }
      if ($null -eq $uuid) {
        return $null
      }
      return [ordered]@{
        arch = & $archName $cpuType $cpuSubtype
        uuid = $uuid
      }
    }

    $results = [System.Collections.Generic.List[object]]::new()
    $fatMagic = & $readUInt 0 4 $true
    if ($fatMagic -eq 0xCAFEBABEL -or $fatMagic -eq 0xCAFEBABFL) {
      # Universal binary, big-endian headers. Java class files share 0xCAFEBABE;
      # their "count" is the class version (45 or more), so a small count and
      # a Mach-O header in every slice tell them apart.
      $is64Fat = $fatMagic -eq 0xCAFEBABFL
      $count = & $readUInt 4 4 $true
      if ($count -lt 1 -or $count -gt 16) {
        return $null
      }
      $entrySize = if ($is64Fat) { 32 } else { 20 }
      for ($index = 0; $index -lt $count; $index++) {
        $entry = 8 + ($index * $entrySize)
        $offset = & $readUInt ($entry + 8) $(if ($is64Fat) { 8 } else { 4 }) $true
        $size = & $readUInt ($entry + $(if ($is64Fat) { 16 } else { 12 })) $(if ($is64Fat) { 8 } else { 4 }) $true
        $slice = & $readSlice $offset ([math]::Min($length, $offset + $size))
        if ($null -ne $slice) {
          $results.Add($slice) | Out-Null
        }
      }
    } else {
      $slice = & $readSlice 0 $length
      if ($null -ne $slice) {
        $results.Add($slice) | Out-Null
      }
    }

    if ($results.Count -eq 0) {
      return $null
    }
    return , $results.ToArray()
  } catch {
    return $null
  } finally {
    if ($null -ne $stream) {
      $stream.Dispose()
    }
  }
}

# The CodeView (RSDS) record of a PE file (a Windows DLL or EXE): the PDB's
# GUID and age, and the PDB's file name without its build-machine directory.
# symbolKey is GUID+age the way symbol servers and crash dumps index a PDB
# (<pdb>/<symbolKey>/<pdb>). $null when the file is not PE or has no RSDS
# debug entry, as MinGW builds linked without --build-id or -g often don't.
function Get-GpPeCodeViewId {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  $stream = $null
  try {
    $stream = [System.IO.File]::OpenRead($Path)
    $reader = [System.IO.BinaryReader]::new($stream)
    $length = $stream.Length
    $at = {
      param([long]$Offset, [int]$Size)
      if ($Offset -lt 0 -or ($Offset + $Size) -gt $length) {
        throw "truncated"
      }
      $stream.Position = $Offset
      $bytes = $reader.ReadBytes($Size)
      switch ($Size) {
        2 { return [long][System.BitConverter]::ToUInt16($bytes, 0) }
        4 { return [long][System.BitConverter]::ToUInt32($bytes, 0) }
      }
    }

    if ($length -lt 0x40 -or (& $at 0 2) -ne 0x5A4D) {
      return $null
    }
    $peHeader = & $at 0x3C 4
    if ((& $at $peHeader 4) -ne 0x00004550) {
      return $null
    }
    $coff = $peHeader + 4
    $sectionCount = & $at ($coff + 2) 2
    $optionalSize = & $at ($coff + 16) 2
    $optional = $coff + 20
    $magic = & $at $optional 2
    $directoryBase = switch ($magic) {
      0x10B { $optional + 96 }
      0x20B { $optional + 112 }
      default { return $null }
    }
    $directoryCount = & $at ($directoryBase - 4) 4
    # IMAGE_DIRECTORY_ENTRY_DEBUG is entry 6.
    if ($directoryCount -le 6) {
      return $null
    }
    $debugRva = & $at ($directoryBase + 48) 4
    $debugSize = & $at ($directoryBase + 52) 4
    if ($debugRva -eq 0 -or $debugSize -eq 0) {
      return $null
    }

    # The debug directory's file offset, from the section that holds its RVA.
    $sections = $optional + $optionalSize
    $debugOffset = $null
    for ($index = 0; $index -lt $sectionCount; $index++) {
      $section = $sections + ($index * 40)
      $virtualSize = & $at ($section + 8) 4
      $virtualAddress = & $at ($section + 12) 4
      $rawSize = & $at ($section + 16) 4
      $rawPointer = & $at ($section + 20) 4
      $span = [math]::Max($virtualSize, $rawSize)
      if ($debugRva -ge $virtualAddress -and $debugRva -lt ($virtualAddress + $span)) {
        $debugOffset = $rawPointer + ($debugRva - $virtualAddress)
        break
      }
    }
    if ($null -eq $debugOffset) {
      return $null
    }

    # IMAGE_DEBUG_DIRECTORY entries are 28 bytes; type 2 is CodeView.
    for ($entry = 0; $entry -lt [math]::Floor($debugSize / 28) -and $entry -lt 64; $entry++) {
      $base = $debugOffset + ($entry * 28)
      if ((& $at ($base + 12) 4) -ne 2) {
        continue
      }
      $dataSize = & $at ($base + 16) 4
      $dataPointer = & $at ($base + 24) 4
      if ($dataSize -lt 24 -or (& $at $dataPointer 4) -ne 0x53445352) {
        continue
      }
      $stream.Position = $dataPointer + 4
      $guidBytes = $reader.ReadBytes(16)
      $age = & $at ($dataPointer + 20) 4
      $nameBytes = [byte[]]@()
      if ($dataSize -gt 24) {
        $stream.Position = $dataPointer + 24
        $nameBytes = $reader.ReadBytes([int][math]::Min($dataSize - 24, 4096))
      }
      $terminator = [array]::IndexOf($nameBytes, [byte]0)
      if ($terminator -ge 0) {
        $nameBytes = $nameBytes[0..([math]::Max(0, $terminator - 1))]
        if ($terminator -eq 0) { $nameBytes = [byte[]]@() }
      }
      $pdbPath = [System.Text.Encoding]::UTF8.GetString([byte[]]$nameBytes)
      # Only the file name: the full path is the build machine's.
      $pdbName = ($pdbPath -split '[\\/]')[-1]
      $guid = [guid]::new([byte[]]$guidBytes)
      $guidText = $guid.ToString("D").ToUpperInvariant()
      return [ordered]@{
        guid = $guidText
        age = $age
        pdb = $(if ([string]::IsNullOrWhiteSpace($pdbName)) { $null } else { $pdbName })
        symbolKey = ("{0}{1:X}" -f ($guid.ToString("N").ToUpperInvariant()), $age)
      }
    }
  } catch {
    return $null
  } finally {
    if ($null -ne $stream) {
      $stream.Dispose()
    }
  }

  return $null
}

function Get-GpProvenanceSettings {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context
  )

  $provenance = if ($Context.Manifest.Contains("provenance") -and ($Context.Manifest["provenance"] -is [System.Collections.IDictionary])) {
    $Context.Manifest["provenance"]
  } else {
    @{}
  }

  return [pscustomobject]@{
    Enabled = -not ($provenance.Contains("enabled") -and -not [bool]$provenance["enabled"])
    Libraries = [string[]]@(@($provenance["libraries"]) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
  }
}

# The git commit a directory is checked out at, and whether its tracked
# files have changes; $null outside a git checkout or without git.
function Get-GpSourceRevision {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    return $null
  }

  $commit = & git -C $Path rev-parse HEAD 2>$null
  if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace([string]$commit)) {
    return $null
  }
  $changes = & git -C $Path status --porcelain --untracked-files=no 2>$null

  return [ordered]@{
    commit = ([string]$commit).Trim()
    dirty = @(@($changes) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) }).Count -gt 0
  }
}

# The files a release records: the launch entry and every library whose file
# name matches provenance.libraries, with paths relative to the payload root
# (the AppDir, the MSI install tree) and, for ELF files, their build ID.
# Symbolic links are left out; the files they point to are listed.
function Get-GpPayloadProvenanceFiles {
  param(
    [Parameter(Mandatory = $true)]
    [string]$PayloadRoot,
    [string[]]$LibraryPatterns = @(),
    [string]$EntryPath
  )

  $root = (Resolve-Path -LiteralPath $PayloadRoot).Path
  $files = [System.Collections.Generic.List[psobject]]::new()
  $describe = {
    param([System.IO.FileInfo]$File, [string]$Role)
    $relativePath = [System.IO.Path]::GetRelativePath($root, $File.FullName) -replace "\\", "/"
    # GetRelativePath returns the full path when the two share no root (a
    # different drive), and ../ when the file is outside the payload; either
    # would publish a build machine path.
    if ([System.IO.Path]::IsPathRooted($relativePath) -or $relativePath -eq ".." -or $relativePath.StartsWith("../")) {
      throw "Provenance file $($File.FullName) is not inside the payload root $root."
    }
    $description = [ordered]@{
      path = $relativePath
      role = $Role
      sizeBytes = $File.Length
      sha256 = Get-GpFileSha256 -Path $File.FullName
      elfBuildId = Get-GpElfBuildId -Path $File.FullName
    }
    # The names an ELF file declares, not the files the loader finds for them.
    $declared = Get-GpElfDynamicNames -Path $File.FullName
    if ($null -ne $declared) {
      $description["elfDeclared"] = $declared
    }
    # Mach-O files (the DMG backend's payload) carry an LC_UUID per
    # architecture instead of a GNU build ID. Only those files get the key.
    $machOUuids = Get-GpMachOUuids -Path $File.FullName
    if ($null -ne $machOUuids) {
      $description["machoUuids"] = $machOUuids
    }
    # A PE file (the MSI's DLLs and EXE) with a CodeView record gets its PDB
    # identity; files without one get no key.
    $codeView = Get-GpPeCodeViewId -Path $File.FullName
    if ($null -ne $codeView) {
      $description["peCodeView"] = $codeView
    }
    [pscustomobject]$description
  }

  if (-not [string]::IsNullOrWhiteSpace($EntryPath) -and (Test-Path -LiteralPath $EntryPath -PathType Leaf)) {
    $files.Add((& $describe (Get-Item -LiteralPath $EntryPath) "entry")) | Out-Null
  }

  if (@($LibraryPatterns).Count -gt 0) {
    $libraries = Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction SilentlyContinue |
      Where-Object { -not ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) } |
      Where-Object {
        $name = $_.Name
        # Shared libraries only: libobjc* would otherwise also match the
        # cmake/libobjc/*.cmake files a toolchain installs beside them. A
        # bundle's binary (libgnustep-back-032.bundle/libgnustep-back-032)
        # has no extension, so that counts too.
        ($name -like "*.so" -or $name -like "*.so.*" -or $name -like "*.dll" -or $name -like "*.dylib" -or [string]::IsNullOrEmpty([System.IO.Path]::GetExtension($name))) -and
          @($LibraryPatterns | Where-Object { $name -like $_ }).Count -gt 0
      }
    # Ordinal, so the order is the same on every host and culture.
    $libraries = [System.IO.FileInfo[]]@($libraries)
    [array]::Sort([string[]]@($libraries | ForEach-Object { $_.FullName }), $libraries, [System.StringComparer]::Ordinal)
    foreach ($library in $libraries) {
      if ($files.Count -gt 0 -and $files[0].role -eq "entry" -and $library.FullName -eq (Get-Item -LiteralPath $EntryPath).FullName) {
        continue
      }
      $files.Add((& $describe $library "library")) | Out-Null
    }
  }

  return @($files.ToArray())
}

# The URL schemes the app opens (integrations.urlSchemes), lower-cased and
# without duplicates. Throws for a scheme an app must not claim: on Windows it
# becomes a key under Software\Classes, where the name of a web scheme or a
# shell class would replace that handler. One letter would read as a drive.
function Get-GpUrlSchemes {
  param(
    [Parameter(Mandatory = $true)]
    [AllowNull()]
    [System.Collections.IDictionary]$Manifest
  )

  $reserved = @(
    "about", "blob", "data", "file", "ftp", "ftps", "http", "https", "javascript", "ldap", "ldaps", "mailto",
    "ms-settings", "news", "search", "search-ms", "sftp", "shell", "sms", "ssh", "tel", "urn", "vbscript", "ws", "wss",
    "allfilesystemobjects", "appid", "applications", "batfile", "clsid", "cmdfile", "comfile", "directory", "drive",
    "exefile", "folder", "interface", "lnkfile", "mime", "protocols", "regfile", "systemfileassociations", "typelib", "unknown"
  )
  $result = [System.Collections.Generic.List[psobject]]::new()
  if ($null -eq $Manifest -or -not $Manifest.Contains("integrations") -or $null -eq $Manifest["integrations"] -or -not $Manifest["integrations"].Contains("urlSchemes")) {
    return @()
  }
  $seen = [System.Collections.Generic.HashSet[string]]::new()
  foreach ($entry in @($Manifest["integrations"]["urlSchemes"])) {
    if ($null -eq $entry) { continue }
    $scheme = ([string]$entry["scheme"]).Trim().ToLowerInvariant()
    if ($scheme -notmatch '\A[a-z][a-z0-9+.-]+\z') {
      throw "integrations.urlSchemes: '$scheme' is not a URL scheme. Use two or more letters, digits, '+', '.' or '-', starting with a letter, without '://'."
    }
    if ($reserved -contains $scheme) {
      throw "integrations.urlSchemes: '$scheme' belongs to the system or to web browsers. Use a scheme of the app's own, such as myapp."
    }
    if ($seen.Add($scheme)) {
      $result.Add([pscustomobject]@{
        Scheme = $scheme
        Description = $(if ($entry.Contains("description")) { ([string]$entry["description"]).Trim() } else { "" })
      }) | Out-Null
    }
  }
  return @($result.ToArray())
}

# The GNUstep toolchain a release must be built with (Roadmap 18D): the
# provenance file a gnustep-cli-new custom toolchain build writes into its
# prefix (gnustep-toolchain-provenance.json), and optionally the lock it was
# built from. GP_TOOLCHAIN_PROVENANCE overrides toolchain.provenanceFile, so
# CI can point at its cached prefix. $null without a toolchain section.
function Get-GpToolchainSettings {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context
  )

  if (-not $Context.Manifest.Contains("toolchain") -or -not ($Context.Manifest["toolchain"] -is [System.Collections.IDictionary])) {
    return $null
  }

  $toolchain = $Context.Manifest["toolchain"]
  $provenance = if (-not [string]::IsNullOrWhiteSpace($env:GP_TOOLCHAIN_PROVENANCE)) {
    $env:GP_TOOLCHAIN_PROVENANCE
  } elseif (-not [string]::IsNullOrWhiteSpace([string]$toolchain["provenanceFile"])) {
    Resolve-GpManifestPath -Context $Context -RelativePath ([string]$toolchain["provenanceFile"])
  } else {
    $null
  }

  return [pscustomobject]@{
    ProvenancePath = $provenance
    LockPath = $(if (-not [string]::IsNullOrWhiteSpace([string]$toolchain["lockFile"])) { Resolve-GpManifestPath -Context $Context -RelativePath ([string]$toolchain["lockFile"]) } else { $null })
    ForeignLibraries = [string[]]@(@($toolchain["foreignLibraries"]) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
  }
}

# The toolchain's provenance file, checked for the fields the packager reads:
# kind, schema_version 1, lock.sha256, components and elf_files (or the
# older elf_build_ids). Returns the build IDs as a set alongside it.
function Read-GpToolchainProvenance {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    throw "The toolchain provenance file was not found: $Path. Set toolchain.provenanceFile or GP_TOOLCHAIN_PROVENANCE to <prefix>/gnustep-toolchain-provenance.json."
  }
  $document = Get-GpJsonFile -Path $Path
  if ([string]$document["kind"] -ne "custom-gnustep-toolchain-provenance" -or [int]$document["schema_version"] -ne 1) {
    throw "$Path is not a gnustep-cli-new toolchain provenance file (kind custom-gnustep-toolchain-provenance, schema_version 1)."
  }

  $buildIds = [System.Collections.Generic.Dictionary[string, bool]]::new([System.StringComparer]::OrdinalIgnoreCase)
  # File name -> the build ID the toolchain built it with, to name both IDs
  # when a staged library doesn't match.
  $buildIdsByName = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::Ordinal)
  if ($document["elf_files"] -is [System.Collections.IDictionary]) {
    foreach ($key in @($document["elf_files"].Keys)) {
      $entry = $document["elf_files"][$key]
      if (($entry -is [System.Collections.IDictionary]) -and -not [string]::IsNullOrWhiteSpace([string]$entry["build_id"])) {
        $buildIds[[string]$entry["build_id"]] = $true
        $buildIdsByName[[System.IO.Path]::GetFileName([string]$key)] = [string]$entry["build_id"]
      }
    }
  }
  if ($document["elf_build_ids"] -is [System.Collections.IDictionary]) {
    foreach ($buildId in @($document["elf_build_ids"].Values)) {
      if (-not [string]::IsNullOrWhiteSpace([string]$buildId)) {
        $buildIds[[string]$buildId] = $true
      }
    }
  }

  return [pscustomobject]@{
    Document = $document
    Name = [string]$document["name"]
    LockSha256 = $(if ($document["lock"] -is [System.Collections.IDictionary]) { [string]$document["lock"]["sha256"] } else { $null })
    BuildIds = $buildIds
    BuildIdsByName = $buildIdsByName
  }
}

# A lock's SHA-256 both as stored and with CRLF line endings turned into LF,
# so a Windows checkout with core.autocrlf still matches a toolchain whose
# lock was hashed on Linux (and the other way round). $null when missing.
function Get-GpToolchainLockSha256Candidates {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    return $null
  }

  $bytes = [System.IO.File]::ReadAllBytes($Path)
  $normalized = [System.Collections.Generic.List[byte]]::new($bytes.Length)
  for ($index = 0; $index -lt $bytes.Length; $index++) {
    if ($bytes[$index] -eq 13 -and ($index + 1) -lt $bytes.Length -and $bytes[$index + 1] -eq 10) {
      continue
    }
    $normalized.Add($bytes[$index])
  }

  $hash = {
    param([byte[]]$Data)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
      return ([System.BitConverter]::ToString($sha.ComputeHash($Data)) -replace "-", "").ToLowerInvariant()
    } finally {
      $sha.Dispose()
    }
  }

  return [pscustomobject]@{
    Raw = & $hash $bytes
    Normalized = & $hash $normalized.ToArray()
  }
}

# Checks a staged payload against the pinned toolchain: the lock it was
# built from is the repo's lock, and every GNUstep library
# (provenance.libraries) with an ELF build ID has one the toolchain built.
# Matching by build ID, not hash, survives stripping and patchelf.
function Test-GpToolchainPin {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [string]$PayloadRoot
  )

  $lines = [System.Collections.Generic.List[string]]::new()
  $issues = [System.Collections.Generic.List[string]]::new()
  $settings = Get-GpToolchainSettings -Context $Context
  if ($null -eq $settings) {
    return [pscustomobject]@{ Lines = @(); Issues = @() }
  }

  try {
    if ([string]::IsNullOrWhiteSpace([string]$settings.ProvenancePath)) {
      throw "No toolchain provenance file is set. Set toolchain.provenanceFile or GP_TOOLCHAIN_PROVENANCE to <prefix>/gnustep-toolchain-provenance.json."
    }
    $toolchain = Read-GpToolchainProvenance -Path ([string]$settings.ProvenancePath)
  } catch {
    $issues.Add(("TOOLCHAIN {0}" -f $_.Exception.Message)) | Out-Null
    return [pscustomobject]@{ Lines = @($issues.ToArray()); Issues = @($issues.ToArray()) }
  }
  $lines.Add(("TOOLCHAIN {0} ({1} build IDs)" -f $toolchain.Name, $toolchain.BuildIds.Count)) | Out-Null

  if (-not [string]::IsNullOrWhiteSpace([string]$settings.LockPath)) {
    $lockSha256 = Get-GpToolchainLockSha256Candidates -Path $settings.LockPath
    $expected = ([string]$toolchain.LockSha256).ToLowerInvariant()
    if ($null -eq $lockSha256) {
      $issues.Add(("TOOLCHAIN lock file not found: {0}" -f $settings.LockPath)) | Out-Null
    } elseif ($expected -ne $lockSha256.Raw -and $expected -ne $lockSha256.Normalized) {
      $issues.Add(("TOOLCHAIN the toolchain was built from a different lock: {0} has sha256 {1} ({2} with LF line endings), the toolchain's lock {3}. Rebuild the toolchain." -f $settings.LockPath, $lockSha256.Raw, $lockSha256.Normalized, $toolchain.LockSha256)) | Out-Null
    } else {
      $lines.Add(("LOCK    {0} sha256 {1}" -f $settings.LockPath, $expected)) | Out-Null
    }
  }

  $patterns = (Get-GpProvenanceSettings -Context $Context).Libraries
  $compared = 0
  foreach ($file in @(Get-GpPayloadProvenanceFiles -PayloadRoot $PayloadRoot -LibraryPatterns $patterns)) {
    if ([string]::IsNullOrWhiteSpace([string]$file.elfBuildId)) {
      continue
    }
    $compared += 1
    $name = [System.IO.Path]::GetFileName([string]$file.path)
    $toolchainBuildId = if ($toolchain.BuildIdsByName.ContainsKey($name)) { $toolchain.BuildIdsByName[$name] } else { $null }
    $built = if ($null -ne $toolchainBuildId) { "the toolchain's $name has build ID $toolchainBuildId" } else { "the toolchain has no file named $name" }
    if ($toolchain.BuildIds.ContainsKey([string]$file.elfBuildId)) {
      $lines.Add(("OK      {0} build ID {1}" -f $file.path, $file.elfBuildId)) | Out-Null
    } elseif (@($settings.ForeignLibraries | Where-Object { $name -like $_ -or ([string]$file.path) -like $_ }).Count -gt 0) {
      $lines.Add(("FOREIGN {0} build ID {1} is not from toolchain {2} ({3}); allowed by toolchain.foreignLibraries" -f $file.path, $file.elfBuildId, $toolchain.Name, $built)) | Out-Null
    } else {
      $issues.Add(("TOOLCHAIN {0} has build ID {1}, which toolchain {2} did not build ({3}): the payload was built with a different GNUstep. If this library is meant to come from elsewhere (the distribution, another build), list it in toolchain.foreignLibraries." -f $file.path, $file.elfBuildId, $toolchain.Name, $built)) | Out-Null
    }
  }
  if ($compared -eq 0) {
    $lines.Add("INFO    no staged GNUstep library has an ELF build ID to compare") | Out-Null
  }

  return [pscustomobject]@{
    Lines = @(@($lines.ToArray()) + @($issues.ToArray()))
    Issues = @($issues.ToArray())
  }
}

# The GNUstep MSYS2 packages a Windows toolchain root was assembled from, read
# from its pacman database (<root>/var/lib/pacman/local/<name>-<version>/desc).
# gnustep-cli-new's doctor reads the same place for managed.toolchain.sources.
# Returns name (without the mingw-w64-clang-x86_64- prefix) and version
# (pkgver-pkgrel), sorted by name; empty when the root has no database.
function Get-GpToolchainMsys2Packages {
  param([Parameter(Mandatory = $true)][string]$Root)

  $database = Join-Path $Root "var/lib/pacman/local"
  if (-not (Test-Path -LiteralPath $database -PathType Container)) {
    return @()
  }
  $wanted = '^(gnustep-.+|libobjc2|libdispatch)$'
  $packages = [System.Collections.Generic.List[object]]::new()
  foreach ($directory in @(Get-ChildItem -LiteralPath $database -Directory -ErrorAction SilentlyContinue)) {
    $descPath = Join-Path $directory.FullName "desc"
    if (-not (Test-Path -LiteralPath $descPath -PathType Leaf)) {
      continue
    }
    # desc is "%FIELD%" lines, each followed by its value(s) and a blank line.
    $fields = @{}
    $current = $null
    foreach ($line in @(Get-Content -LiteralPath $descPath)) {
      if ($line -match '^%([A-Z]+)%$') {
        $current = $Matches[1]
      } elseif ($null -ne $current -and -not [string]::IsNullOrWhiteSpace($line) -and -not $fields.ContainsKey($current)) {
        $fields[$current] = $line.Trim()
      }
    }
    if (-not $fields.ContainsKey("NAME") -or -not $fields.ContainsKey("VERSION")) {
      continue
    }
    $name = $fields["NAME"] -replace '^mingw-w64-clang-(x86_64|aarch64)-', ''
    if ($name -notmatch $wanted) {
      continue
    }
    $packages.Add([ordered]@{ name = $name; version = $fields["VERSION"] }) | Out-Null
  }
  return @($packages | Sort-Object -Property { $_["name"] } -CaseSensitive)
}

# GNUstep runtime libraries in a package payload that aren't the toolchain's.
# Every gnustep-base, gnustep-gui, back bundle and libobjc library in the
# payload must be byte-identical to a copy in the toolchain root the app was
# built against (the patch layer's copies are in the root too). Catches a
# payload that picked up a library from an older stage, a cached build or the
# host MSYS2: after a GNUstep update the old gnustep-base-1_31.dll can sit
# next to the new gnustep-base-1_32.dll, or an old copy keep the new name.
# Returns one entry per library: RelativePath, Reason ("not-in-toolchain" or
# "differs"), Sha256 and ToolchainSha256 (the root's digests, joined).
function Get-GpPayloadForeignToolchainLibraries {
  param(
    [Parameter(Mandatory = $true)][string]$ToolchainRoot,
    [Parameter(Mandatory = $true)][string]$PayloadRoot,
    [string[]]$Patterns = @(
      "gnustep-base-*.dll", "gnustep-gui-*.dll", "libgnustep-back-*.dll", "libobjc*.dll",
      "libgnustep-base.so*", "libgnustep-gui.so*", "libobjc.so*"
    )
  )

  if (-not (Test-Path -LiteralPath $ToolchainRoot -PathType Container) -or -not (Test-Path -LiteralPath $PayloadRoot -PathType Container)) {
    return @()
  }
  $matchesPattern = {
    param([string]$Name)
    @($Patterns | Where-Object { $Name -like $_ }).Count -gt 0
  }

  $toolchainDigests = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.HashSet[string]]]::new([System.StringComparer]::OrdinalIgnoreCase)
  foreach ($file in @(Get-ChildItem -LiteralPath $ToolchainRoot -Recurse -File -Force -ErrorAction SilentlyContinue)) {
    if (-not (& $matchesPattern $file.Name)) {
      continue
    }
    if (-not $toolchainDigests.ContainsKey($file.Name)) {
      $toolchainDigests[$file.Name] = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    }
    try {
      $toolchainDigests[$file.Name].Add((Get-FileHash -Algorithm SHA256 -LiteralPath $file.FullName).Hash.ToLowerInvariant()) | Out-Null
    } catch {
      continue
    }
  }

  $payloadFull = [System.IO.Path]::GetFullPath($PayloadRoot).TrimEnd('/', '\')
  $found = [System.Collections.Generic.List[object]]::new()
  foreach ($file in @(Get-ChildItem -LiteralPath $payloadFull -Recurse -File -Force -ErrorAction SilentlyContinue | Sort-Object FullName)) {
    if (-not (& $matchesPattern $file.Name)) {
      continue
    }
    $relative = $file.FullName.Substring($payloadFull.Length).TrimStart('/', '\') -replace '\\', '/'
    $digest = (Get-FileHash -Algorithm SHA256 -LiteralPath $file.FullName).Hash.ToLowerInvariant()
    if (-not $toolchainDigests.ContainsKey($file.Name)) {
      $found.Add([pscustomobject]@{ RelativePath = $relative; Reason = "not-in-toolchain"; Sha256 = $digest; ToolchainSha256 = $null }) | Out-Null
    } elseif (-not $toolchainDigests[$file.Name].Contains($digest)) {
      $found.Add([pscustomobject]@{
        RelativePath = $relative
        Reason = "differs"
        Sha256 = $digest
        ToolchainSha256 = [string]::Join(", ", @($toolchainDigests[$file.Name] | Sort-Object))
      }) | Out-Null
    }
  }
  return @($found)
}

# The GNUstep versions a gnustep-cli-new toolchain root carries, read from the
# files GNUstep itself writes: GSConfig.h (base), GSVersion.h (gui),
# config-noarch.make (make) and libobjc.pc (libobjc2). A source-built toolchain
# also has component-inventory.json with each component's upstream commit, which
# matters: the Linux v0.1.8 toolchain says base 1.31.1 but is built from
# libs-base master, while Windows ships MSYS2's 1.31.1 release headers. Returns
# $null when the root has no GNUstep headers.
function Get-GpGnustepToolchainVersions {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root
  )

  if ([string]::IsNullOrWhiteSpace($Root) -or -not (Test-Path -LiteralPath $Root -PathType Container)) {
    return $null
  }
  $rootFull = (Resolve-Path -LiteralPath $Root).Path.TrimEnd('\', '/')
  $wanted = @{
    "GSConfig.h" = "base"
    "GSVersion.h" = "gui"
    "config-noarch.make" = "make"
    "libobjc.pc" = "objc"
  }
  $found = @{}
  foreach ($file in @(Get-ChildItem -LiteralPath $rootFull -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $wanted.ContainsKey($_.Name) })) {
    $key = $wanted[$file.Name]
    $path = $file.FullName -replace '\\', '/'
    if ($key -eq "base" -and $path -notmatch '/GNUstepBase/GSConfig\.h$') { continue }
    if ($key -eq "gui" -and $path -notmatch '/GNUstepGUI/GSVersion\.h$') { continue }
    if ($key -eq "make" -and $path -notmatch '/Makefiles/config-noarch\.make$') { continue }
    if ($key -eq "objc" -and $path -notmatch '/pkgconfig/libobjc\.pc$') { continue }
    # A Windows root has both <root>/include and <root>/clang64/include; the
    # CLANG64 prefix is the one `gnustep build` compiles against.
    if (-not $found.ContainsKey($key) -or ($path -match '/clang64/' -and $found[$key] -notmatch '/clang64/')) {
      $found[$key] = $file.FullName
    }
  }
  if (-not $found.ContainsKey("base")) {
    return $null
  }

  $patterns = @{
    base = '^\s*#\s*define\s+GNUSTEP_BASE_VERSION\s+"?([0-9][0-9.]*)'
    gui = '^\s*#\s*define\s+GNUSTEP_GUI_VERSION\s+"?([0-9][0-9.]*)'
    make = '^\s*GNUSTEP_MAKE_VERSION\s*=\s*([0-9][0-9.]*)'
    objc = '^\s*Version:\s*([0-9][0-9.]*)'
  }
  $versions = [ordered]@{ base = $null; gui = $null; make = $null; objc = $null }
  foreach ($key in @("base", "gui", "make", "objc")) {
    if ($found.ContainsKey($key)) {
      foreach ($line in @(Get-Content -LiteralPath $found[$key])) {
        if ($line -match $patterns[$key]) {
          $versions[$key] = $Matches[1]
          break
        }
      }
    }
  }

  $sources = @()
  $inventoryPath = Join-Path $rootFull "component-inventory.json"
  if (Test-Path -LiteralPath $inventoryPath -PathType Leaf) {
    try {
      $inventory = Get-Content -Raw -LiteralPath $inventoryPath | ConvertFrom-Json
      $sources = @(
        foreach ($component in @($inventory.components)) {
          # A Windows inventory can say TBD: that's not a revision.
          if ($component.PSObject.Properties["name"] -and $component.PSObject.Properties["source_revision"] -and
            ([string]$component.source_revision) -match '^[0-9a-fA-F]{7,}$') {
            [ordered]@{ name = [string]$component.name; revision = [string]$component.source_revision }
          }
        }
      )
    } catch {
      $sources = @()
    }
  }

  $variantInfo = Get-GpToolchainVariant -Root $rootFull
  $packages = @(Get-GpToolchainMsys2Packages -Root $rootFull)
  $baseHeaders = ($found["base"] -replace '\\', '/')
  $relativeBase = $baseHeaders.Substring($rootFull.Length).TrimStart('/')
  return [ordered]@{
    base = $versions.base
    gui = $versions.gui
    make = $versions.make
    objc = $versions.objc
    headers = (Split-Path -Parent (Split-Path -Parent $relativeBase)) -replace '\\', '/'
    builtFrom = $(if ($sources.Count -gt 0) { "source" } else { "packages" })
    sources = $sources
    # MSYS2 package versions (Windows roots). The header version can't tell
    # MSYS2's own build from gnustep-cli-new's rebuild of the same release;
    # the package release can (1.31.1-9 vs 1.31.1-10.5).
    packages = $packages
    variant = $(if ($variantInfo) { $variantInfo.variant } else { "stock" })
    patches = $(if ($variantInfo) { [string[]]$variantInfo.patches } else { [string[]]@() })
  }
}

function Format-GpGnustepToolchainVersions {
  param([Parameter(Mandatory = $true)][System.Collections.IDictionary]$Versions)

  $parts = @(
    foreach ($key in @("base", "gui", "make", "objc")) {
      $label = @{ base = "gnustep-base"; gui = "gnustep-gui"; make = "gnustep-make"; objc = "libobjc2" }[$key]
      "{0} {1}" -f $label, $(if ($Versions[$key]) { $Versions[$key] } else { "?" })
    }
  )
  $line = [string]::Join(", ", $parts)
  $baseSource = @($Versions["sources"] | Where-Object { $_["name"] -eq "libs-base" }) | Select-Object -First 1
  if ($baseSource) {
    $line += " (built from source; libs-base {0})" -f $baseSource["revision"].Substring(0, [Math]::Min(10, $baseSource["revision"].Length))
  } else {
    $basePackage = @($Versions["packages"] | Where-Object { $null -ne $_ -and $_["name"] -eq "gnustep-base" }) | Select-Object -First 1
    if ($basePackage) {
      $line += " (MSYS2 package gnustep-base {0})" -f $basePackage["version"]
    } else {
      $line += " (packaged release headers)"
    }
  }
  if ($Versions.Contains("variant") -and $Versions["variant"] -eq "patched") {
    $line += "; patched variant: {0} carried patch(es)" -f @($Versions["patches"]).Count
  }
  return $line
}

# The toolchain variant a gnustep-cli-new root was set up with. gnustep-cli-new
# v0.1.9 and later can lay a "patch layer" of carried GNUstep fixes over the
# Windows toolchain (`gnustep setup --variant patched`). The install records it
# in state/cli-state.json: toolchain_variant ("stock" or "patched"; absent on
# installs from before v0.1.9, which are stock) and carry_layer (release, sha256
# and patch ids, or null). The layer's own manifest, <root>/carry-layer.json,
# lists the files it replaced. Returns $null when the root has no state file.
function Get-GpToolchainVariant {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Root
  )

  $statePath = Join-Path (Join-Path $Root "state") "cli-state.json"
  if ([string]::IsNullOrWhiteSpace($Root) -or -not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
    return $null
  }
  $state = Get-Content -Raw -LiteralPath $statePath | ConvertFrom-Json
  $variant = "stock"
  if ($state.PSObject.Properties["toolchain_variant"] -and -not [string]::IsNullOrWhiteSpace([string]$state.toolchain_variant)) {
    $variant = [string]$state.toolchain_variant
  }
  $release = $null
  $sha256 = $null
  $patches = @()
  if ($state.PSObject.Properties["carry_layer"] -and $null -ne $state.carry_layer) {
    $layer = $state.carry_layer
    if ($layer.PSObject.Properties["release"]) { $release = [string]$layer.release }
    if ($layer.PSObject.Properties["sha256"]) { $sha256 = [string]$layer.sha256 }
    if ($layer.PSObject.Properties["patches"]) { $patches = @($layer.patches | ForEach-Object { [string]$_ }) }
  }
  $carriedFiles = @()
  $carriedFileHashes = @()
  $layerPath = Join-Path $Root "carry-layer.json"
  if (Test-Path -LiteralPath $layerPath -PathType Leaf) {
    $layerManifest = Get-Content -Raw -LiteralPath $layerPath | ConvertFrom-Json
    if ($layerManifest.PSObject.Properties["files"]) {
      $carriedFiles = @($layerManifest.files | ForEach-Object { ([string]$_.path) -replace '\\', '/' })
      # v0.1.10 and later record each file's patched and stock digests.
      $carriedFileHashes = @(
        foreach ($file in @($layerManifest.files)) {
          [pscustomobject]@{
            Path = ([string]$file.path) -replace '\\', '/'
            Sha256 = $(if ($file.PSObject.Properties["sha256"]) { ([string]$file.sha256).ToLowerInvariant() } else { $null })
            StockSha256 = $(if ($file.PSObject.Properties["stock_sha256"]) { ([string]$file.stock_sha256).ToLowerInvariant() } else { $null })
          }
        }
      )
    }
  }
  return [ordered]@{
    variant = $variant
    carryLayerRelease = $release
    carryLayerSha256 = $sha256
    patches = [string[]]$patches
    carriedFiles = [string[]]$carriedFiles
    carriedFileHashes = @($carriedFileHashes)
  }
}

# The reusable workflow's after-setup check for toolchain-variant: patched.
# Prints the layer's release and patch ids, or a GitHub error annotation when
# the root doesn't report the patched variant. Returns the step's exit code.
function Invoke-GpPatchedToolchainCheck {
  param([string]$Root)

  $info = if ([string]::IsNullOrWhiteSpace($Root)) { $null } else { Get-GpToolchainVariant -Root $Root }
  if ($null -eq $info -or $info.variant -ne "patched") {
    $found = if ($null -eq $info) { "no state/cli-state.json" } else { "variant '$($info.variant)'" }
    Write-Host "::error title=toolchain-variant::toolchain-variant is 'patched', but the toolchain at $Root reports $found after setup."
    return 1
  }
  Write-Host ("Toolchain variant: patched (carry layer {0}, {1} patch(es), {2} carried file(s))" -f $info.carryLayerRelease, @($info.patches).Count, @($info.carriedFiles).Count)
  @($info.patches) | ForEach-Object { Write-Host "  patch: $_" }
  @($info.carriedFiles) | ForEach-Object { Write-Host "  carried file: $_" }
  return 0
}

# Files in a package payload that are the stock build of a file the patch layer
# replaces. A payload staged from a patched toolchain should carry the patched
# copies; a stock copy means the stage picked up the library from somewhere
# else (an older stage, the host, a copy made before the layer), and the app
# would quietly lose the carried fixes. Files are matched by name and judged by
# digest against the layer's stock_sha256, which gnustep-cli-new v0.1.10 and
# later record. Returns one entry per stock copy: RelativePath, CarriedPath.
function Get-GpPayloadStockCarriedFiles {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$VariantInfo,
    [Parameter(Mandatory = $true)]
    [string]$PayloadRoot
  )

  $byName = @{}
  foreach ($entry in @($VariantInfo["carriedFileHashes"])) {
    if ($null -eq $entry -or [string]::IsNullOrWhiteSpace([string]$entry.StockSha256)) {
      continue
    }
    $name = Split-Path -Leaf $entry.Path
    if (-not $byName.ContainsKey($name)) {
      $byName[$name] = [System.Collections.Generic.List[object]]::new()
    }
    $byName[$name].Add($entry) | Out-Null
  }
  if ($byName.Count -eq 0 -or -not (Test-Path -LiteralPath $PayloadRoot -PathType Container)) {
    return @()
  }

  $rootFull = [System.IO.Path]::GetFullPath($PayloadRoot).TrimEnd('/', '\')
  $found = [System.Collections.Generic.List[object]]::new()
  foreach ($file in @(Get-ChildItem -LiteralPath $rootFull -Recurse -File -Force -ErrorAction SilentlyContinue)) {
    if (-not $byName.ContainsKey($file.Name)) {
      continue
    }
    try {
      $digest = (Get-FileHash -Algorithm SHA256 -LiteralPath $file.FullName).Hash.ToLowerInvariant()
    } catch {
      continue
    }
    foreach ($entry in $byName[$file.Name]) {
      if ($digest -eq $entry.StockSha256 -and $digest -ne $entry.Sha256) {
        $found.Add([pscustomobject]@{
          RelativePath = ($file.FullName.Substring($rootFull.Length).TrimStart('/', '\') -replace '\\', '/')
          CarriedPath = $entry.Path
        }) | Out-Null
        break
      }
    }
  }
  return @($found)
}

# Checks the reusable workflow's toolchain-variant input before setup runs.
# Returns $null when the request is fine, else the reason it can't work:
# an unknown value, `patched` on a backend whose toolchain has no patch layer
# (Windows has one from gnustep-cli-new v0.1.9, Linux from v0.1.10; macOS has
# none), or `patched` with a stable gnustep-cli-new manifest older than the
# first release with a layer for that backend. A manifest URL that isn't a release
# asset (a mirror, a -dev build) isn't judged; setup reports it.
function Get-GpToolchainVariantProblem {
  param(
    [string]$Variant,
    [string]$Backend,
    [string]$ManifestUrl
  )

  $value = if ([string]::IsNullOrWhiteSpace($Variant)) { "stock" } else { $Variant.Trim() }
  if ($value -notin @("stock", "patched")) {
    return "toolchain-variant must be 'stock' or 'patched', not '$value'."
  }
  if ($value -eq "stock") {
    return $null
  }
  $minimum = switch ($Backend) {
    "msi" { [version]::new(0, 1, 9) }
    "appimage" { [version]::new(0, 1, 10) }
    default { $null }
  }
  if ($null -eq $minimum) {
    return "toolchain-variant 'patched' needs the MSI or AppImage backend: gnustep-cli-new has patch layers only for its Windows and Linux toolchains, so the $Backend toolchain is always stock."
  }
  $minimumTag = "v{0}" -f $minimum
  $tag = Get-GpGnustepCliReleaseTag -Url $ManifestUrl
  if ($tag -and $tag -match '^v(\d+)\.(\d+)\.(\d+)$') {
    $version = [version]::new([int]$Matches[1], [int]$Matches[2], [int]$Matches[3])
    if ($version -lt $minimum) {
      return "toolchain-variant 'patched' with the $Backend backend needs gnustep-cli-new $minimumTag or later, but gnustep-cli-manifest-url is $tag, which has no patch layer for it. Pin the $minimumTag (or later) manifest, bootstrap URL and digests (docs/gnustep-cli-new-integration.md)."
    }
  }
  return $null
}

# The pinned toolchain, for the release's provenance: its name, lock hash
# and the commits of its components, without the build machine's paths.
function Get-GpToolchainProvenanceSummary {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context
  )

  $settings = Get-GpToolchainSettings -Context $Context
  if ($null -eq $settings -or [string]::IsNullOrWhiteSpace([string]$settings.ProvenancePath) -or -not (Test-Path -LiteralPath $settings.ProvenancePath)) {
    return $null
  }

  try {
    $toolchain = Read-GpToolchainProvenance -Path $settings.ProvenancePath
  } catch {
    return $null
  }

  return [ordered]@{
    name = $toolchain.Name
    lockSha256 = $toolchain.LockSha256
    components = @(
      foreach ($component in @($toolchain.Document["components"])) {
        if ($component -is [System.Collections.IDictionary]) {
          [ordered]@{
            name = [string]$component["name"]
            resolvedCommit = [string]$component["resolved_commit"]
          }
        }
      }
    )
  }
}

# A record of what a release was built from that is safe to publish: no
# absolute paths from the build machine. It sits beside the artifact as
# <artifact-base>.provenance.json. Returns its path, or $null when
# provenance.enabled is false.
function Write-GpProvenanceDocument {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [string]$Backend,
    [Parameter(Mandatory = $true)]
    [string]$ArtifactPath,
    [Parameter(Mandatory = $true)]
    [string]$PayloadRoot,
    [string]$EntryPath,
    [string[]]$RelatedArtifactPaths = @(),
    # Files already described with Get-GpPayloadProvenanceFiles, for a
    # backend whose payload is gone (or changed) by the time the artifact is
    # final, such as the DMG's signed volume tree. PayloadRoot is then unused.
    [object[]]$Files,
    # Copy-GpRuntimeLibraryLicenses' Libraries.
    [object[]]$RuntimeLibraries = @()
  )

  $settings = Get-GpProvenanceSettings -Context $Context
  if (-not $settings.Enabled) {
    return $null
  }

  $package = $Context.Manifest["package"]
  $artifact = Get-Item -LiteralPath $ArtifactPath
  $document = [ordered]@{
    formatVersion = 1
    backend = $Backend
    package = [ordered]@{
      id = [string]$package["id"]
      name = [string]$package["name"]
      version = [string]$package["version"]
    }
    artifact = [ordered]@{
      name = $artifact.Name
      sizeBytes = $artifact.Length
      sha256 = Get-GpFileSha256 -Path $artifact.FullName
    }
    # Other files the same build publishes, such as the MSI's portable ZIP.
    relatedArtifacts = @(
      foreach ($relatedPath in @($RelatedArtifactPaths | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and (Test-Path -LiteralPath $_ -PathType Leaf) })) {
        $related = Get-Item -LiteralPath $relatedPath
        [ordered]@{
          name = $related.Name
          sizeBytes = $related.Length
          sha256 = Get-GpFileSha256 -Path $related.FullName
        }
      }
    )
    source = Get-GpSourceRevision -Path $Context.ManifestRoot
    packager = Get-GpSourceRevision -Path $Context.ToolRoot
    toolchain = Get-GpToolchainProvenanceSummary -Context $Context
    # What the gnustep-cli-new toolchain the build ran against reports; null
    # outside the reusable workflow's default host setup.
    gnustepVersions = $(if (-not [string]::IsNullOrWhiteSpace($env:GP_GNUSTEP_CLI_ROOT)) { Get-GpGnustepToolchainVersions -Root $env:GP_GNUSTEP_CLI_ROOT } else { $null })
    files = @(if ($PSBoundParameters.ContainsKey("Files")) { $Files } else { Get-GpPayloadProvenanceFiles -PayloadRoot $PayloadRoot -LibraryPatterns $settings.Libraries -EntryPath $EntryPath })
    # The Linux release the packages below are from, such as "ubuntu 24.04".
    distribution = $(if ($IsLinux) { Get-GpLinuxDistributionName } else { $null })
    runtimeLibraries = @($RuntimeLibraries)
    # The AppImage's launcher has libfuse and more built in.
    launcherCommit = $(if ($Backend -eq "appimage") { Get-GpAppImageLauncherCommit -Path $artifact.FullName } else { $null })
  }

  $path = Get-GpArtifactSidecarPath -ArtifactPath $ArtifactPath -Suffix "provenance.json"
  $document | ConvertTo-Json -Depth 10 | Set-Content -Path $path -Encoding utf8
  return $path
}

# The commit of github.com/AppImage/type2-runtime an AppImage's launcher says it
# was built from, or $null. The launcher is under 1 MB, at the start of the file.
function Get-GpAppImageLauncherCommit {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  $reader = [System.IO.BinaryReader]::new([System.IO.File]::OpenRead($Path))
  try {
    $start = $reader.ReadBytes(1048576)
  } finally {
    $reader.Dispose()
  }
  $match = [regex]::Match([System.Text.Encoding]::Latin1.GetString($start), 'github\.com/AppImage/type2-runtime/commit/([0-9a-f]{7,40})')
  return $(if ($match.Success) { $match.Groups[1].Value } else { $null })
}

function Get-GpLinuxDistributionName {
  param(
    [string]$Path = "/etc/os-release"
  )

  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    return $null
  }
  $values = @{}
  foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
    if ($line -match '^(?<key>ID|VERSION_ID)="?(?<value>[^"]*)"?$') { $values[$Matches["key"]] = $Matches["value"] }
  }
  return ("{0} {1}" -f $values["ID"], $values["VERSION_ID"]).Trim()
}

function Get-GpArtifactSidecarPath {
  param(
    [Parameter(Mandatory = $true)]
    [string]$ArtifactPath,
    [Parameter(Mandatory = $true)]
    [string]$Suffix
  )

  $artifactDirectory = Split-Path -Parent $ArtifactPath
  $artifactBaseName = [System.IO.Path]::GetFileNameWithoutExtension($ArtifactPath)
  return (Join-Path $artifactDirectory ("{0}.{1}" -f $artifactBaseName, $Suffix))
}

# Why a URL can't be used by the static-https-feed provider, or null if it can.
# The package and its feed are public to whoever can open them, so a password or
# token in a URL would be too.
function Get-GpStaticUrlProblem {
  param(
    [AllowNull()]
    [AllowEmptyString()]
    [string]$Url,
    [switch]$AllowQuery
  )

  $uri = $null
  if (-not [System.Uri]::TryCreate($Url, [System.UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -ne "https" -or [string]::IsNullOrEmpty($uri.Host)) {
    return "must be a full https:// URL."
  }
  if (-not [string]::IsNullOrEmpty($uri.UserInfo)) {
    return "must not contain a user name or password."
  }
  if (-not $AllowQuery -and ($Url.Contains("?") -or $Url.Contains("#"))) {
    return "must not contain a query ('?') or a fragment ('#')."
  }
  return $null
}

function Get-GpUpdateProviderKind {
  return "github-release-feed"
}

# Backends that emit updater runtime config and update-feed sidecars. Others (dmg)
# ignore the updates block and report that as a note, so they need no feed URL.
function Test-GpBackendEmitsUpdates {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Backend
  )

  return ($Backend -in @("msi", "appimage"))
}

# The build host's CPU in AppImage spelling: x86_64 or aarch64.
function Get-GpHostArchitecture {
  $machine = ""
  try { $machine = ([string](& uname -m 2>$null)).Trim() } catch { $machine = "" }
  if ([string]::IsNullOrWhiteSpace($machine)) {
    $machine = [string][System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture
  }
  switch -Regex ($machine) {
    '^(x86_64|amd64|X64)$' { return "x86_64" }
    '^(aarch64|arm64|Arm64)$' { return "aarch64" }
    default { throw "Unsupported build host architecture '$machine'." }
  }
}

# The CPU architecture a backend builds for, in its own spelling: the one
# place update feeds, artifact names ({arch}) and AppRun take it from. The
# AppImage backend builds for backends.appimage.architecture (x86_64 or
# aarch64), or the build host's when that is unset; appimagetool runs only
# on its own architecture, so the two must match. The MSI is x64 only.
function Get-GpBackendArchitecture {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Backend,
    [System.Collections.IDictionary]$Manifest
  )

  switch ($Backend) {
    "appimage" {
      $configured = $null
      if ($null -ne $Manifest -and ($Manifest["backends"] -is [System.Collections.IDictionary]) -and
          ($Manifest["backends"]["appimage"] -is [System.Collections.IDictionary]) -and
          -not [string]::IsNullOrWhiteSpace([string]$Manifest["backends"]["appimage"]["architecture"])) {
        $configured = [string]$Manifest["backends"]["appimage"]["architecture"]
      }
      if ($null -eq $configured) {
        return Get-GpHostArchitecture
      }
      if ($configured -notin @("x86_64", "aarch64")) {
        throw "backends.appimage.architecture must be x86_64 or aarch64, not '$configured'."
      }
      return $configured
    }
    "msi" { return "x64" }
    default { return $null }
  }
}

# The update-feed platform token for a backend and architecture: linux-x64,
# linux-arm64, windows-x64, windows-arm64, or macos for the DMG backend. The
# updater matches it exactly against the running machine.
function Get-GpUpdatePlatform {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Backend,
    [string]$Architecture
  )

  if ($Backend -eq "dmg") {
    return "macos"
  }
  if ([string]::IsNullOrWhiteSpace($Architecture)) {
    $Architecture = Get-GpBackendArchitecture -Backend $Backend
  }
  $arch = switch -Regex ([string]$Architecture) {
    '^(x86_64|x64|amd64)$' { "x64"; break }
    '^(aarch64|arm64)$' { "arm64"; break }
    default { throw "Unknown architecture '$Architecture' for update platform." }
  }
  switch ($Backend) {
    "msi" { return "windows-$arch" }
    "appimage" { return "linux-$arch" }
    default { return $Backend }
  }
}

# Problems with a feed's assets that would make clients pick the wrong one:
# two assets with the same backend and platform in a release, and, for
# clients before v0.1.9 that take the first asset whose backend matches, a
# non-x64 asset listed before that backend's x64 asset.
function Test-GpUpdateFeedAssets {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Feed
  )

  $issues = [System.Collections.Generic.List[string]]::new()
  foreach ($release in @($Feed["releases"])) {
    if (-not ($release -is [System.Collections.IDictionary])) { continue }
    $version = [string]$release["version"]
    $seen = @{}
    $firstPlatformByBackend = @{}
    foreach ($asset in @($release["assets"])) {
      if (-not ($asset -is [System.Collections.IDictionary])) { continue }
      $backend = [string]$asset["backend"]
      $platform = [string]$asset["platform"]
      $key = "$backend|$platform"
      if ($seen.ContainsKey($key)) {
        $issues.Add(("Release {0} has two {1} assets for platform '{2}': {3} and {4}." -f $version, $backend, $platform, $seen[$key], [string]$asset["name"])) | Out-Null
      } else {
        $seen[$key] = [string]$asset["name"]
      }
      if (-not $firstPlatformByBackend.ContainsKey($backend)) {
        $firstPlatformByBackend[$backend] = $platform
      }
    }
    foreach ($backend in $firstPlatformByBackend.Keys) {
      $first = $firstPlatformByBackend[$backend]
      $hasX64 = @(@($release["assets"]) | Where-Object { $_ -is [System.Collections.IDictionary] -and [string]$_["backend"] -eq $backend -and ([string]$_["platform"]).EndsWith("-x64") }).Count -gt 0
      if ($hasX64 -and -not ([string]$first).EndsWith("-x64")) {
        $issues.Add(("Release {0} lists a {1} asset for '{2}' before the x64 one. Updaters before gnustep-packager v0.1.9 install the first {1} asset, so list x64 first." -f $version, $backend, $first)) | Out-Null
      }
    }
  }
  return [string[]]@($issues.ToArray())
}

function Get-GpUpdateRuntimeConfigRelativePath {
  param(
    [Parameter(Mandatory = $true)]
    [string]$MetadataRootRelative
  )

  return (Join-Path (Join-Path $MetadataRootRelative "updates") "gnustep-packager-update.json")
}

function Get-GpUpdateFeedSidecarPath {
  param(
    [Parameter(Mandatory = $true)]
    [string]$ArtifactPath
  )

  return (Get-GpArtifactSidecarPath -ArtifactPath $ArtifactPath -Suffix "update-feed.json")
}

function Get-GpUpdateSettings {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [string]$Backend
  )

  $manifest = $Context.Manifest
  $package = $manifest["package"]
  $payload = $manifest["payload"]
  $updates = if ($manifest.Contains("updates") -and ($manifest["updates"] -is [System.Collections.IDictionary])) {
    $manifest["updates"]
  } else {
    @{}
  }
  $backendConfig = if ($manifest.Contains("backends") -and ($manifest["backends"] -is [System.Collections.IDictionary]) -and $manifest["backends"].Contains($Backend) -and ($manifest["backends"][$Backend] -is [System.Collections.IDictionary])) {
    $manifest["backends"][$Backend]
  } else {
    @{}
  }
  $backendUpdates = if ($backendConfig.Contains("updates") -and ($backendConfig["updates"] -is [System.Collections.IDictionary])) {
    $backendConfig["updates"]
  } else {
    @{}
  }
  $github = if ($updates.Contains("github") -and ($updates["github"] -is [System.Collections.IDictionary])) {
    $updates["github"]
  } else {
    @{}
  }

  $provider = if ($updates.Contains("provider") -and -not [string]::IsNullOrWhiteSpace([string]$updates["provider"])) {
    [string]$updates["provider"]
  } else {
    Get-GpUpdateProviderKind
  }
  $channel = if ($updates.Contains("channel") -and -not [string]::IsNullOrWhiteSpace([string]$updates["channel"])) {
    [string]$updates["channel"]
  } else {
    "stable"
  }
  $githubOwner = if ($github.Contains("owner")) { [string]$github["owner"] } else { $null }
  $githubRepo = if ($github.Contains("repo")) { [string]$github["repo"] } else { $null }
  $tagPattern = if ($github.Contains("tagPattern") -and -not [string]::IsNullOrWhiteSpace([string]$github["tagPattern"])) {
    [string]$github["tagPattern"]
  } else {
    "v{version}"
  }
  $tokenMap = @{
    name = [string]$package["name"]
    version = [string]$package["version"]
    packageId = [string]$package["id"]
    backend = $Backend
    channel = $channel
    owner = $(if ($null -ne $githubOwner) { $githubOwner } else { "" })
    repo = $(if ($null -ne $githubRepo) { $githubRepo } else { "" })
  }
  $resolvedTag = Resolve-GpPatternTokens -Pattern $tagPattern -Tokens $tokenMap
  $releaseNotesUrlPattern = if ($github.Contains("releaseNotesUrlPattern") -and -not [string]::IsNullOrWhiteSpace([string]$github["releaseNotesUrlPattern"])) {
    [string]$github["releaseNotesUrlPattern"]
  } elseif (-not [string]::IsNullOrWhiteSpace($githubOwner) -and -not [string]::IsNullOrWhiteSpace($githubRepo)) {
    "https://github.com/{owner}/{repo}/releases/tag/{tag}"
  } else {
    $null
  }
  $releaseNotesUrl = if (-not [string]::IsNullOrWhiteSpace($releaseNotesUrlPattern)) {
    Resolve-GpPatternTokens -Pattern $releaseNotesUrlPattern -Tokens (@{
      owner = $(if ($null -ne $githubOwner) { $githubOwner } else { "" })
      repo = $(if ($null -ne $githubRepo) { $githubRepo } else { "" })
      tag = $resolvedTag
      version = [string]$package["version"]
      name = [string]$package["name"]
      packageId = [string]$package["id"]
      backend = $Backend
      channel = $channel
    })
  } else {
    $null
  }
  $assetBaseUrl = $null
  if ($provider -eq "static-https-feed") {
    # Nothing here may come from GitHub settings: defaults.json fills some in.
    $static = if ($updates.Contains("static") -and ($updates["static"] -is [System.Collections.IDictionary])) { $updates["static"] } else { @{} }
    $urlTokens = @{}
    foreach ($key in @("name", "version", "packageId", "backend", "channel")) {
      $urlTokens[$key] = [System.Uri]::EscapeDataString([string]$tokenMap[$key])
    }
    $urlTokens["tag"] = [System.Uri]::EscapeDataString($resolvedTag)
    $githubOwner = $null
    $githubRepo = $null
    $releaseNotesUrlPattern = $null
    $releaseNotesUrl = $null
    if (-not [string]::IsNullOrWhiteSpace([string]$static["assetBaseUrl"])) {
      $assetBaseUrl = (Resolve-GpPatternTokens -Pattern ([string]$static["assetBaseUrl"]) -Tokens $urlTokens).TrimEnd("/") + "/"
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$static["releaseNotesUrlPattern"])) {
      $releaseNotesUrlPattern = [string]$static["releaseNotesUrlPattern"]
      $releaseNotesUrl = Resolve-GpPatternTokens -Pattern $releaseNotesUrlPattern -Tokens $urlTokens
    }
  }
  $feedUrl = if ($backendUpdates.Contains("feedUrl") -and -not [string]::IsNullOrWhiteSpace([string]$backendUpdates["feedUrl"])) {
    [string]$backendUpdates["feedUrl"]
  } elseif ($updates.Contains("feedUrl") -and -not [string]::IsNullOrWhiteSpace([string]$updates["feedUrl"])) {
    [string]$updates["feedUrl"]
  } else {
    $null
  }

  return [pscustomobject]@{
    Enabled = [bool]($updates.Contains("enabled") -and $updates["enabled"])
    Provider = $provider
    Channel = $channel
    FeedUrl = $feedUrl
    MinimumCheckIntervalHours = $(if ($updates.Contains("minimumCheckIntervalHours")) { [int]$updates["minimumCheckIntervalHours"] } else { 24 })
    StartupDelaySeconds = $(if ($updates.Contains("startupDelaySeconds")) { [int]$updates["startupDelaySeconds"] } else { 15 })
    PublicEDKey = $(if ($updates.Contains("publicEDKey") -and -not [string]::IsNullOrWhiteSpace([string]$updates["publicEDKey"])) { [string]$updates["publicEDKey"] } else { $null })
    Backend = $Backend
    Platform = Get-GpUpdatePlatform -Backend $Backend -Architecture (Get-GpBackendArchitecture -Backend $Backend -Manifest $Context.Manifest)
    RuntimeConfigRelativePath = Get-GpUpdateRuntimeConfigRelativePath -MetadataRootRelative ([string]$payload["metadataRoot"])
    # Where the release's files are served, for static-https-feed; else null.
    AssetBaseUrl = $assetBaseUrl
    # Tag and ReleaseNotesUrl are set for every provider; Owner and Repo only
    # for github-release-feed.
    GitHub = [pscustomobject]@{
      Owner = $githubOwner
      Repo = $githubRepo
      TagPattern = $tagPattern
      Tag = $resolvedTag
      ReleaseNotesUrlPattern = $releaseNotesUrlPattern
      ReleaseNotesUrl = $releaseNotesUrl
    }
    BackendSettings = [hashtable](Copy-GpValue -Value $backendUpdates)
  }
}

function Get-GpGitHubReleaseAssetUrl {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$UpdateSettings,
    [Parameter(Mandatory = $true)]
    [string]$AssetName
  )

  if ([string]::IsNullOrWhiteSpace([string]$UpdateSettings.GitHub.Owner) -or
      [string]::IsNullOrWhiteSpace([string]$UpdateSettings.GitHub.Repo) -or
      [string]::IsNullOrWhiteSpace([string]$UpdateSettings.GitHub.Tag)) {
    return $null
  }

  return ("https://github.com/{0}/{1}/releases/download/{2}/{3}" -f
    [string]$UpdateSettings.GitHub.Owner,
    [string]$UpdateSettings.GitHub.Repo,
    [System.Uri]::EscapeDataString([string]$UpdateSettings.GitHub.Tag),
    [System.Uri]::EscapeDataString($AssetName))
}

# The download URL of one of a release's files, for either provider.
function Get-GpUpdateAssetUrl {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$UpdateSettings,
    [Parameter(Mandatory = $true)]
    [string]$AssetName
  )

  if ([string]$UpdateSettings.Provider -ne "static-https-feed") {
    return (Get-GpGitHubReleaseAssetUrl -UpdateSettings $UpdateSettings -AssetName $AssetName)
  }
  if ([string]::IsNullOrWhiteSpace([string]$UpdateSettings.AssetBaseUrl)) {
    return $null
  }
  return ([string]$UpdateSettings.AssetBaseUrl + [System.Uri]::EscapeDataString($AssetName))
}

function Write-GpUpdateRuntimeConfig {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [string]$Backend,
    [Parameter(Mandatory = $true)]
    [string]$MetadataRoot,
    # The launcher the updater relaunches after installing, relative to the
    # install root (the folder holding metadata/updates). Optional.
    [string]$LauncherRelativePath
  )

  $settings = Get-GpUpdateSettings -Context $Context -Backend $Backend
  if (-not $settings.Enabled) {
    return $null
  }

  $package = $Context.Manifest["package"]
  $configRoot = Ensure-GpDirectory -Path (Join-Path $MetadataRoot "updates")
  $configPath = Join-Path $configRoot "gnustep-packager-update.json"
  $document = [ordered]@{
    formatVersion = 1
    package = [ordered]@{
      id = [string]$package["id"]
      name = [string]$package["name"]
      displayName = Get-GpPackageDisplayName -Manifest $Context.Manifest
      version = [string]$package["version"]
      manufacturer = [string]$package["manufacturer"]
      backend = $Backend
      platform = $settings.Platform
    }
    updates = [ordered]@{
      enabled = [bool]$settings.Enabled
      provider = $settings.Provider
      channel = $settings.Channel
      feedUrl = $settings.FeedUrl
      minimumCheckIntervalHours = [int]$settings.MinimumCheckIntervalHours
      startupDelaySeconds = [int]$settings.StartupDelaySeconds
      publicEDKey = $settings.PublicEDKey
      releaseNotesUrl = $settings.GitHub.ReleaseNotesUrl
      github = [ordered]@{
        owner = $settings.GitHub.Owner
        repo = $settings.GitHub.Repo
        tag = $settings.GitHub.Tag
      }
    }
  }

  if ($settings.Provider -eq "static-https-feed") {
    $document["updates"].Remove("github")
  }

  if (-not [string]::IsNullOrWhiteSpace($LauncherRelativePath)) {
    $document["package"]["launcherRelativePath"] = ($LauncherRelativePath -replace "\\", "/")
  }

  $document | ConvertTo-Json -Depth 20 | Set-Content -Path $configPath -Encoding utf8
  return $configPath
}

function Get-GpPngDimensions {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  # A PNG starts with an 8-byte signature, then the IHDR chunk: width and height
  # are big-endian 32-bit values at bytes 16 and 20.
  $bytes = [byte[]]::new(24)
  $stream = [System.IO.File]::OpenRead($Path)
  try {
    if ($stream.Read($bytes, 0, 24) -lt 24) { return $null }
  } finally {
    $stream.Dispose()
  }
  $signature = @(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
  for ($i = 0; $i -lt 8; $i++) {
    if ($bytes[$i] -ne $signature[$i]) { return $null }
  }
  if ([System.Text.Encoding]::ASCII.GetString($bytes, 12, 4) -ne "IHDR") { return $null }
  $width = ([int64]$bytes[16] -shl 24) -bor ([int64]$bytes[17] -shl 16) -bor ([int64]$bytes[18] -shl 8) -bor [int64]$bytes[19]
  $height = ([int64]$bytes[20] -shl 24) -bor ([int64]$bytes[21] -shl 16) -bor ([int64]$bytes[22] -shl 8) -bor [int64]$bytes[23]
  return [pscustomobject]@{ Width = [int]$width; Height = [int]$height }
}

function Get-GpPackageIconSource {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context
  )

  # The app's PNG icon, for catalogs and download pages: package.icon if set,
  # else the AppImage icon, else the MSI icon when it is a PNG (an MSI icon is
  # normally an .ico, which isn't used). Paths are relative to the stage root.
  $manifest = $Context.Manifest
  $candidates = New-Object System.Collections.Generic.List[object]
  $package = $manifest["package"]
  if (($package -is [System.Collections.IDictionary]) -and $package.Contains("icon") -and ($package["icon"] -is [string]) -and -not [string]::IsNullOrWhiteSpace($package["icon"])) {
    $candidates.Add([pscustomobject]@{ Field = "package.icon"; RelativePath = [string]$package["icon"]; Explicit = $true }) | Out-Null
  }
  if ($manifest.Contains("backends") -and ($manifest["backends"] -is [System.Collections.IDictionary])) {
    foreach ($backendName in @("appimage", "msi")) {
      $backend = $manifest["backends"][$backendName]
      if (($backend -is [System.Collections.IDictionary]) -and $backend.Contains("iconRelativePath") -and ($backend["iconRelativePath"] -is [string]) -and -not [string]::IsNullOrWhiteSpace($backend["iconRelativePath"])) {
        $candidates.Add([pscustomobject]@{ Field = ("backends.{0}.iconRelativePath" -f $backendName); RelativePath = [string]$backend["iconRelativePath"]; Explicit = $false }) | Out-Null
      }
    }
  }

  $stageRoot = Resolve-GpManifestPath -Context $Context -RelativePath ([string]$manifest["payload"]["stageRoot"])
  foreach ($candidate in $candidates) {
    $path = Join-Path $stageRoot $candidate.RelativePath
    $isPng = [System.IO.Path]::GetExtension($candidate.RelativePath).ToLowerInvariant() -eq ".png"
    if (-not $isPng) {
      if ($candidate.Explicit) { throw "package.icon must name a staged .png file: $($candidate.RelativePath)" }
      continue
    }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
      if ($candidate.Explicit) { throw "package.icon was not found in the stage: $path" }
      continue
    }
    $size = Get-GpPngDimensions -Path $path
    if ($null -eq $size) {
      if ($candidate.Explicit) { throw "package.icon is not a PNG file: $path" }
      continue
    }
    return [pscustomobject]@{ Field = $candidate.Field; Path = $path; Width = $size.Width; Height = $size.Height }
  }
  return $null
}

function Write-GpPackageIconSidecar {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [string]$ArtifactPath
  )

  $source = Get-GpPackageIconSource -Context $Context
  if ($null -eq $source) {
    return $null
  }
  $iconPath = Get-GpArtifactSidecarPath -ArtifactPath $ArtifactPath -Suffix "icon.png"
  Copy-Item -LiteralPath $source.Path -Destination $iconPath -Force
  $warning = $null
  if ([Math]::Min($source.Width, $source.Height) -lt 256) {
    $warning = ("The app icon ({0}) is {1}x{2}; download pages show it best at 256x256 or larger." -f $source.Field, $source.Width, $source.Height)
    Write-Warning $warning
  }
  return [pscustomobject]@{
    Path = $iconPath
    Name = [System.IO.Path]::GetFileName($iconPath)
    Sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $iconPath).Hash.ToLowerInvariant()
    Width = $source.Width
    Height = $source.Height
    SourceField = $source.Field
    Warning = $warning
  }
}

function New-GpUpdateFeedDocument {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [string]$Backend,
    [Parameter(Mandatory = $true)]
    [object[]]$Assets,
    # From Write-GpPackageIconSidecar; adds package.icon.
    [psobject]$Icon
  )

  $settings = Get-GpUpdateSettings -Context $Context -Backend $Backend
  if (-not $settings.Enabled) {
    return $null
  }

  $package = $Context.Manifest["package"]
  $document = [ordered]@{
    formatVersion = 1
    provider = $settings.Provider
    generatedAt = (Get-Date).ToString("o")
    channel = $settings.Channel
    feedUrl = $settings.FeedUrl
    package = [ordered]@{
      id = [string]$package["id"]
      name = [string]$package["name"]
      displayName = Get-GpPackageDisplayName -Manifest $Context.Manifest
      version = [string]$package["version"]
      manufacturer = [string]$package["manufacturer"]
    }
    source = [ordered]@{
      github = [ordered]@{
        owner = $settings.GitHub.Owner
        repo = $settings.GitHub.Repo
      }
    }
    releases = @(
      [ordered]@{
        version = [string]$package["version"]
        tag = $settings.GitHub.Tag
        releaseNotesUrl = $settings.GitHub.ReleaseNotesUrl
        assets = @($Assets)
      }
    )
  }
  if ($settings.Provider -eq "static-https-feed") {
    $document["source"] = [ordered]@{ static = [ordered]@{ assetBaseUrl = $settings.AssetBaseUrl } }
  }
  # Additive within formatVersion 1: catalogs and download pages read these;
  # the updater ignores them.
  if ($package.Contains("summary") -and ($package["summary"] -is [string]) -and -not [string]::IsNullOrWhiteSpace($package["summary"])) {
    $document["package"]["summary"] = [string]$package["summary"]
  }
  if ($null -ne $Icon) {
    $document["package"]["icon"] = [ordered]@{
      name = $Icon.Name
      url = Get-GpUpdateAssetUrl -UpdateSettings $settings -AssetName $Icon.Name
      sha256 = $Icon.Sha256
      width = $Icon.Width
      height = $Icon.Height
    }
  }
  return $document
}

function Write-GpUpdateFeedDocument {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [string]$Backend,
    [Parameter(Mandatory = $true)]
    [string]$ArtifactPath,
    [Parameter(Mandatory = $true)]
    [object[]]$Assets,
    [psobject]$Icon
  )

  $document = New-GpUpdateFeedDocument -Context $Context -Backend $Backend -Assets $Assets -Icon $Icon
  if ($null -eq $document) {
    return $null
  }

  $feedPath = Get-GpUpdateFeedSidecarPath -ArtifactPath $ArtifactPath
  $document | ConvertTo-Json -Depth 20 | Set-Content -Path $feedPath -Encoding utf8
  return $feedPath
}

function Escape-GpPwshLiteral {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Value
  )

  return ($Value -replace "'", "''")
}

function Escape-GpBashLiteral {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Value
  )

  $replacement = "'`"`'`"`'"
  return ($Value -replace "'", $replacement)
}

function Resolve-GpDefaultPosixShellProgram {
  param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("bash", "sh")]
    [string]$Name
  )

  if ($IsWindows) {
    return $Name
  }

  foreach ($candidate in @("/usr/bin/$Name", "/bin/$Name")) {
    if (Test-Path -LiteralPath $candidate -PathType Leaf) {
      return $candidate
    }
  }

  return $Name
}

function Move-GpPathEntryToEnd {
  param(
    [Parameter(Mandatory = $true)]
    [string]$PathValue,
    [Parameter(Mandatory = $true)]
    [string]$Entry
  )

  $separator = [System.IO.Path]::PathSeparator
  $normalizedEntry = $Entry.TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
  $kept = [System.Collections.Generic.List[string]]::new()
  $found = $false

  foreach ($item in ($PathValue -split [regex]::Escape([string]$separator))) {
    if ([string]::IsNullOrWhiteSpace($item)) {
      continue
    }

    $normalizedItem = $item.TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    if ($normalizedItem -eq $normalizedEntry) {
      $found = $true
      continue
    }

    $kept.Add($item) | Out-Null
  }

  if ($found) {
    $kept.Add($Entry) | Out-Null
  }

  return [string]::Join([string]$separator, $kept)
}

# Whether an app that fetches https can find trusted certificate authorities.
# gnustep-base takes them from the GSTLSCAFile default, then GS_TLS_CA_FILE, then
# SSL_CERT_FILE, and otherwise from the system's store, falling back to its own
# GSTLS/ca-certificates.crt resource. With strict host verification (libs-base
# 586eba532), a connection fails when it finds none, so this warns before the
# app reaches users. A warning, not an error: the target's system store may
# well be enough, and only the target can show that.
function Get-GpTlsCaBundleStatus {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    # The extracted or installed package.
    [Parameter(Mandatory = $true)]
    [string]$RootPath
  )

  function Get-GpManifestSection {
    param([object]$Parent, [string[]]$Keys)

    $current = $Parent
    foreach ($key in $Keys) {
      if (-not ($current -is [System.Collections.IDictionary]) -or -not $current.Contains($key)) {
        return $null
      }
      $current = $current[$key]
    }
    return $current
  }

  $manifest = $Context.Manifest
  $declared = Get-GpManifestSection -Parent $manifest -Keys @("validation", "fetchesHttps")
  $applies = if ($null -ne $declared) {
    $declared -eq $true
  } else {
    (Get-GpManifestSection -Parent $manifest -Keys @("updates", "enabled")) -eq $true
  }
  if (-not $applies) {
    return [pscustomobject]@{ Applies = $false; Source = $null; Warning = $null }
  }

  foreach ($keys in @(
    @("backends", "appimage", "gnustepConfig", "globalDefaults", "GSTLSCAFile"),
    @("packagedDefaults", "appDomain", "values", "GSTLSCAFile")
  )) {
    if (Get-GpManifestSection -Parent $manifest -Keys $keys) {
      return [pscustomobject]@{ Applies = $true; Source = ("default GSTLSCAFile ({0})" -f [string]::Join(".", $keys[0..($keys.Count - 2)])); Warning = $null }
    }
  }

  foreach ($name in @("GS_TLS_CA_FILE", "SSL_CERT_FILE")) {
    if (Get-GpManifestSection -Parent $manifest -Keys @("launch", "env", $name)) {
      return [pscustomobject]@{ Applies = $true; Source = ("launch environment {0}" -f $name); Warning = $null }
    }
  }

  $bundled = @(Get-ChildItem -LiteralPath $RootPath -Recurse -File -Filter "ca-certificates.crt" -ErrorAction SilentlyContinue |
    Where-Object { (Split-Path -Leaf (Split-Path -Parent $_.FullName)) -eq "GSTLS" -and (Select-String -LiteralPath $_.FullName -SimpleMatch -Quiet -Pattern "BEGIN CERTIFICATE") })
  if ($bundled.Count -gt 0) {
    return [pscustomobject]@{ Applies = $true; Source = $bundled[0].FullName; Warning = $null }
  }

  return [pscustomobject]@{
    Applies = $true
    Source = $null
    Warning = "This app fetches https, but the package has no CA bundle: no GSTLS/ca-certificates.crt from gnustep-base, and no GS_TLS_CA_FILE, SSL_CERT_FILE or GSTLSCAFile setting. It depends on the target's system store, and with strict TLS (gnustep-cli v0.1.5) its connections fail if that store can't be read. Stage gnustep-base's GSTLS resources, or set one of those. If the app doesn't fetch https, set validation.fetchesHttps to false."
  }
}

function Get-GpShellCommandPath {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Invocation
  )

  if (($Invocation.ShellKind -notin @("bash", "sh")) -or [string]::IsNullOrWhiteSpace($env:GP_GNUSTEP_CLI_ROOT)) {
    return $env:PATH
  }

  $pathValue = $env:PATH
  foreach ($toolPath in @(
    (Join-Path $env:GP_GNUSTEP_CLI_ROOT "bin"),
    (Join-Path $env:GP_GNUSTEP_CLI_ROOT "Tools"),
    (Join-Path $env:GP_GNUSTEP_CLI_ROOT "System/Tools")
  )) {
    $pathValue = Move-GpPathEntryToEnd -PathValue $pathValue -Entry $toolPath
  }

  return $pathValue
}

function Get-GpShellInvocation {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$ShellConfig,
    [Parameter(Mandatory = $true)]
    [string]$Command
  )

  $bootstrapCommands = @()
  if ($ShellConfig.Contains("bootstrapCommands")) {
    $bootstrapCommands = @($ShellConfig["bootstrapCommands"])
  }

  $environment = @{}
  if ($ShellConfig.Contains("environment") -and ($ShellConfig["environment"] -is [System.Collections.IDictionary])) {
    $environment = $ShellConfig["environment"]
  }

  $kind = [string]$ShellConfig["kind"]

  switch ($kind) {
    "pwsh" {
      $parts = @()
      foreach ($key in $environment.Keys) {
        $parts += "`$env:$key = '$(Escape-GpPwshLiteral -Value ([string]$environment[$key]))'"
      }
      foreach ($bootstrap in $bootstrapCommands) {
        if (-not [string]::IsNullOrWhiteSpace($bootstrap)) {
          $parts += $bootstrap
        }
      }
      $parts += $Command
      $program = if ($ShellConfig.Contains("program")) {
        [string]$ShellConfig["program"]
      } elseif (($env:OS -eq "Windows_NT") -and -not (Get-Command pwsh -ErrorAction SilentlyContinue)) {
        "powershell"
      } else {
        "pwsh"
      }
      return [pscustomobject]@{
        FilePath     = $program
        ArgumentList = @("-NoProfile", "-Command", ($parts -join "; "))
        ShellKind    = $kind
      }
    }

    "powershell" {
      $parts = @()
      foreach ($key in $environment.Keys) {
        $parts += "`$env:$key = '$(Escape-GpPwshLiteral -Value ([string]$environment[$key]))'"
      }
      foreach ($bootstrap in $bootstrapCommands) {
        if (-not [string]::IsNullOrWhiteSpace($bootstrap)) {
          $parts += $bootstrap
        }
      }
      $parts += $Command
      return [pscustomobject]@{
        FilePath     = $(if ($ShellConfig.Contains("program")) { [string]$ShellConfig["program"] } else { "powershell" })
        ArgumentList = @("-NoProfile", "-Command", ($parts -join "; "))
        ShellKind    = $kind
      }
    }

    "bash" {
      $parts = @()
      $parts += "export PATH='/clang64/bin:/usr/bin:/bin':`$PATH"
      foreach ($key in $environment.Keys) {
        $parts += "export $key='$(Escape-GpBashLiteral -Value ([string]$environment[$key]))'"
      }
      foreach ($bootstrap in $bootstrapCommands) {
        if (-not [string]::IsNullOrWhiteSpace($bootstrap)) {
          $parts += $bootstrap
        }
      }
      $parts += $Command
      return [pscustomobject]@{
        FilePath     = $(if ($ShellConfig.Contains("program")) { [string]$ShellConfig["program"] } else { Resolve-GpDefaultPosixShellProgram -Name "bash" })
        ArgumentList = @("-lc", ($parts -join "; "))
        ShellKind    = $kind
      }
    }

    "sh" {
      $parts = @()
      foreach ($key in $environment.Keys) {
        $parts += "export $key='$(Escape-GpBashLiteral -Value ([string]$environment[$key]))'"
      }
      foreach ($bootstrap in $bootstrapCommands) {
        if (-not [string]::IsNullOrWhiteSpace($bootstrap)) {
          $parts += $bootstrap
        }
      }
      $parts += $Command
      return [pscustomobject]@{
        FilePath     = $(if ($ShellConfig.Contains("program")) { [string]$ShellConfig["program"] } else { Resolve-GpDefaultPosixShellProgram -Name "sh" })
        ArgumentList = @("-lc", ($parts -join "; "))
        ShellKind    = $kind
      }
    }

    "msys2-bash" {
      $msysRoot = if ($ShellConfig.Contains("msysRoot")) { [string]$ShellConfig["msysRoot"] } else { Resolve-GpDefaultMsysRoot }
      $envExe = Join-Path $msysRoot "usr\bin\env.exe"
      $parts = @()
      $parts += "export PATH='/clang64/bin:/usr/bin:/bin':`$PATH"
      foreach ($key in $environment.Keys) {
        $parts += "export $key='$(Escape-GpBashLiteral -Value ([string]$environment[$key]))'"
      }
      foreach ($bootstrap in $bootstrapCommands) {
        if (-not [string]::IsNullOrWhiteSpace($bootstrap)) {
          $parts += $bootstrap
        }
      }
      $parts += $Command
      return [pscustomobject]@{
        FilePath     = $envExe
        ArgumentList = @("MSYSTEM=CLANG64", "CHERE_INVOKING=1", "/usr/bin/bash", "-lc", ($parts -join "; "))
        ShellKind    = $kind
      }
    }
  }

  throw "Unsupported shell kind: $kind"
}

# The MSYS2-style root whose shell runs packager-owned commands such as theme builds. The managed
# gnustep-cli-new root (GP_GNUSTEP_CLI_ROOT) comes first: it carries the GNUstep toolchain, make
# and gnustep-config. MSYS2_LOCATION is often only the bootstrap shell, without them.
function Resolve-GpDefaultMsysRoot {
  $candidates = [System.Collections.Generic.List[string]]::new()

  if (-not [string]::IsNullOrWhiteSpace($env:GP_GNUSTEP_CLI_ROOT)) {
    $candidates.Add($env:GP_GNUSTEP_CLI_ROOT) | Out-Null
  }
  if (-not [string]::IsNullOrWhiteSpace($env:MSYS2_LOCATION)) {
    $candidates.Add($env:MSYS2_LOCATION) | Out-Null
  }
  if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
    $candidates.Add((Join-Path $env:LOCALAPPDATA "gnustep-cli")) | Out-Null
  }
  $candidates.Add("C:\msys64") | Out-Null

  foreach ($candidate in $candidates) {
    if ([string]::IsNullOrWhiteSpace($candidate)) {
      continue
    }
    if (Test-Path -LiteralPath (Join-Path $candidate "usr\bin\env.exe")) {
      return $candidate
    }
  }

  return "C:\msys64"
}

function Invoke-GpCapturedProcess {
  param(
    [Parameter(Mandatory = $true)]
    [string]$FilePath,
    [string[]]$ArgumentList = @(),
    [string]$WorkingDirectory
  )

  $tempRoot = [System.IO.Path]::GetTempPath()
  $streamId = [guid]::NewGuid().ToString("N")
  $stdoutPath = Join-Path $tempRoot ("gp-process-{0}.stdout.tmp" -f $streamId)
  $stderrPath = Join-Path $tempRoot ("gp-process-{0}.stderr.tmp" -f $streamId)

  try {
    $parameters = @{
      FilePath = $FilePath
      ArgumentList = @($ArgumentList)
      Wait = $true
      PassThru = $true
      RedirectStandardOutput = $stdoutPath
      RedirectStandardError = $stderrPath
    }
    if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) {
      $parameters["WorkingDirectory"] = $WorkingDirectory
    }

    $process = Start-Process @parameters
    $stdout = if (Test-Path $stdoutPath) { Get-Content -Raw -Path $stdoutPath } else { "" }
    $stderr = if (Test-Path $stderrPath) { Get-Content -Raw -Path $stderrPath } else { "" }

    return [pscustomobject]@{
      ExitCode = [int]$process.ExitCode
      StdOut = [string]$stdout
      StdErr = [string]$stderr
    }
  } finally {
    foreach ($path in @($stdoutPath, $stderrPath)) {
      if (Test-Path $path) {
        Remove-Item -Force $path
      }
    }
  }
}

function New-GpTimestamp {
  return (Get-Date -Format "yyyyMMdd-HHmmss-fff")
}

function Ensure-GpDirectory {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  New-Item -ItemType Directory -Force -Path $Path | Out-Null
  return $Path
}

function Get-GpOutputPaths {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context
  )

  $outputs = $Context.Manifest["outputs"]
  return [pscustomobject]@{
    Root           = Resolve-GpManifestPath -Context $Context -RelativePath $outputs["root"]
    PackageRoot    = Resolve-GpManifestPath -Context $Context -RelativePath $outputs["packageRoot"]
    LogRoot        = Resolve-GpManifestPath -Context $Context -RelativePath $outputs["logRoot"]
    TempRoot       = Resolve-GpManifestPath -Context $Context -RelativePath $outputs["tempRoot"]
    ValidationRoot = Resolve-GpManifestPath -Context $Context -RelativePath $outputs["validationRoot"]
  }
}

function New-GpCommandLogPath {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [string]$CommandName
  )

  $outputPaths = Get-GpOutputPaths -Context $Context
  $commandLogRoot = Ensure-GpDirectory -Path (Join-Path $outputPaths.LogRoot $CommandName)
  return (Join-Path $commandLogRoot ("{0}.log" -f (New-GpTimestamp)))
}

function Get-GpLaunchContract {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context
  )

  $manifest = $Context.Manifest
  $payload = $manifest["payload"]
  $launch = $manifest["launch"]
  $stageRoot = Resolve-GpManifestPath -Context $Context -RelativePath $Context.Manifest["payload"]["stageRoot"]
  $combinedResourceRoots = @()

  foreach ($item in @($payload["resourceRoots"])) {
    $combinedResourceRoots += @($item)
  }
  foreach ($item in @($launch["resourceRoots"])) {
    $combinedResourceRoots += @($item)
  }
  $combinedResourceRoots = @($combinedResourceRoots | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)

  $nativePathPrepend = @()
  foreach ($item in @($launch["pathPrepend"])) {
    if (-not [string]::IsNullOrWhiteSpace($item)) {
      $nativePathPrepend += @(Resolve-GpPathRelativeToBase -BasePath $stageRoot -Path $item)
    }
  }

  $nativeResourceRoots = @()
  foreach ($item in $combinedResourceRoots) {
    $nativeResourceRoots += @(Resolve-GpPathRelativeToBase -BasePath $stageRoot -Path $item)
  }

  $entryPath = Resolve-GpPathRelativeToBase -BasePath $stageRoot -Path $launch["entryRelativePath"]
  # {@callerDirectory}: start the app in the directory it was launched from
  # instead of a directory in the package. Only AppRun supports it.
  if ([string]$launch["workingDirectory"] -eq "{@callerDirectory}") {
    if ($Context.TargetPlatform -ne "linux") {
      throw ("launch.workingDirectory {{@callerDirectory}} is supported for Linux (AppImage) only. Set it under platformOverrides.linux.launch.workingDirectory and keep a package directory for {0}." -f $Context.TargetPlatform)
    }
    $workingDirectoryPath = $null
  } else {
    $workingDirectoryPath = Resolve-GpPathRelativeToBase -BasePath $stageRoot -Path $launch["workingDirectory"]
  }

  return [pscustomobject]@{
    StageRoot             = $stageRoot
    EntryRelativePath     = [string]$launch["entryRelativePath"]
    EntryPath             = $entryPath
    WorkingDirectory      = [string]$launch["workingDirectory"]
    WorkingDirectoryPath  = $workingDirectoryPath
    Arguments             = [string[]]@($launch["arguments"])
    PathPrepend           = [string[]]@($launch["pathPrepend"])
    PathPrependPaths      = [string[]]$nativePathPrepend
    ResourceRoots         = [string[]]$combinedResourceRoots
    ResourceRootPaths     = [string[]]$nativeResourceRoots
    Environment           = [hashtable](Get-GpNormalizedLaunchEnvironment -Environment $launch["env"])
    WindowsEntryPath      = Convert-GpNativePathToWindows -Path $entryPath
    PosixEntryPath        = Convert-GpNativePathToPosix -Path $entryPath
  }
}

function Get-GpValidationSection {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest,
    [Parameter(Mandatory = $true)]
    [string]$SectionName
  )

  if ($Manifest.Contains("validation") -and
      ($Manifest["validation"] -is [System.Collections.IDictionary]) -and
      $Manifest["validation"].Contains($SectionName) -and
      ($Manifest["validation"][$SectionName] -is [System.Collections.IDictionary])) {
    return $Manifest["validation"][$SectionName]
  }

  return @{}
}

function Get-GpPackageContractDeclarations {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [ValidateSet("packageContract", "installedResult")]
    [string]$SectionName = "packageContract",
    [string]$Backend
  )

  $manifest = $Context.Manifest
  $section = Get-GpValidationSection -Manifest $manifest -SectionName $SectionName
  $declarations = [System.Collections.Generic.List[psobject]]::new()
  $autoKinds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
  $declaredThemeNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

  $index = 0
  foreach ($item in @($section["requiredContent"])) {
    if (-not ($item -is [System.Collections.IDictionary])) {
      $index += 1
      continue
    }

    $kind = if ($item.Contains("kind")) { [string]$item["kind"] } else { $null }
    if ([string]::IsNullOrWhiteSpace($kind)) {
      $index += 1
      continue
    }

    $null = $autoKinds.Add($kind)
    if ($kind -eq "bundled-theme" -and $item.Contains("name") -and -not [string]::IsNullOrWhiteSpace([string]$item["name"])) {
      $null = $declaredThemeNames.Add([string]$item["name"])
    }
    $declarations.Add([pscustomobject]@{
      Kind = $kind
      Path = $(if ($item.Contains("path")) { [string]$item["path"] } else { $null })
      Value = $(if ($item.Contains("value")) { [string]$item["value"] } else { $null })
      Name = $(if ($item.Contains("name")) { [string]$item["name"] } else { $null })
      Theme = $(if ($item.Contains("theme")) { [string]$item["theme"] } else { $null })
      StrictTheme = $false
      Source = ("validation.{0}.requiredContent[{1}]" -f $SectionName, $index)
    }) | Out-Null
    $index += 1
  }

  $packagedDefaults = Get-GpPackagedDefaults -Manifest $manifest
  if (-not [string]::IsNullOrWhiteSpace([string]$packagedDefaults.DefaultTheme) -and -not $autoKinds.Contains("default-theme")) {
    $declarations.Add([pscustomobject]@{
      Kind = "default-theme"
      Path = $null
      Value = [string]$packagedDefaults.DefaultTheme
      Name = "defaultTheme"
      Source = "packagedDefaults.defaultTheme"
    }) | Out-Null
  }

  $contextBackend = if (-not [string]::IsNullOrWhiteSpace($Backend)) {
    $Backend
  } elseif ($Context.PSObject.Properties["Backend"]) {
    [string]$Context.Backend
  } else {
    $null
  }
  foreach ($theme in @(Get-GpThemeInputs -Manifest $manifest -Backend $contextBackend -ActiveOnly)) {
    if (($theme.Required -or $theme.Default) -and -not [string]::IsNullOrWhiteSpace([string]$theme.Name) -and -not $declaredThemeNames.Contains([string]$theme.Name)) {
      $declarations.Add([pscustomobject]@{
        Kind = "bundled-theme"
        Path = $null
        Value = $null
        Name = [string]$theme.Name
        Theme = $null
        StrictTheme = $true
        Source = $theme.Source
      }) | Out-Null
      $null = $declaredThemeNames.Add([string]$theme.Name)
    }
  }

  return @($declarations.ToArray())
}

function Get-GpValidationRelativePaths {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [ValidateSet("packageContract", "installedResult")]
    [string]$SectionName
  )

  $section = Get-GpValidationSection -Manifest $Context.Manifest -SectionName $SectionName
  return [string[]]@($section["requiredPaths"] | Where-Object { $_ -is [string] -and -not [string]::IsNullOrWhiteSpace([string]$_) })
}

function Get-GpAppPayloadRoot {
  param(
    [Parameter(Mandatory = $true)]
    [string]$RootPath,
    [Parameter(Mandatory = $true)]
    [string]$Backend
  )

  if ($Backend -eq "appimage") {
    return (Join-Path $RootPath "usr")
  }

  return $RootPath
}

# Where a backend places the generated THIRD-PARTY-NOTICES report, relative to the
# packaged or installed root. Most backends mirror the staged metadata tree; the
# DMG backend places the report at the volume root next to the app bundle.
function Get-GpNoticeReportRelativePath {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest,
    [string]$Backend
  )

  if ($Backend -eq "dmg") {
    $fileName = "THIRD-PARTY-NOTICES.txt"
    if ($Manifest.Contains("backends") -and ($Manifest["backends"] -is [System.Collections.IDictionary]) -and
        $Manifest["backends"].Contains("dmg") -and ($Manifest["backends"]["dmg"] -is [System.Collections.IDictionary]) -and
        $Manifest["backends"]["dmg"].Contains("noticeReport") -and ($Manifest["backends"]["dmg"]["noticeReport"] -is [System.Collections.IDictionary]) -and
        $Manifest["backends"]["dmg"]["noticeReport"].Contains("fileName") -and
        -not [string]::IsNullOrWhiteSpace([string]$Manifest["backends"]["dmg"]["noticeReport"]["fileName"])) {
      $fileName = [string]$Manifest["backends"]["dmg"]["noticeReport"]["fileName"]
    }
    return $fileName
  }

  return (Join-Path ([string]$Manifest["payload"]["metadataRoot"]) "THIRD-PARTY-NOTICES.txt")
}

function Get-GpUpdaterHelperCandidates {
  param(
    [Parameter(Mandatory = $true)]
    [string]$EntryRelativePath
  )

  $entryDirectory = Split-Path -Parent $EntryRelativePath
  if ([string]::IsNullOrWhiteSpace($entryDirectory)) {
    $entryDirectory = "."
  }

  return [string[]]@(
    (Join-Path $entryDirectory "gp-update-helper"),
    (Join-Path $entryDirectory "gp-update-helper.exe"),
    (Join-Path (Join-Path $entryDirectory "Helpers") "gp-update-helper"),
    (Join-Path (Join-Path $entryDirectory "Helpers") "gp-update-helper.exe")
  )
}

# The AppImage's backends.appimage.gnustepConfig.systemRoot, with '/'
# separators and no trailing one, or $null.
function Get-GpAppImageSystemRoot {
  param(
    [System.Collections.IDictionary]$Manifest
  )

  if ($null -eq $Manifest) {
    return $null
  }
  $backends = $Manifest["backends"]
  if (($backends -is [System.Collections.IDictionary]) -and ($backends["appimage"] -is [System.Collections.IDictionary]) -and
      ($backends["appimage"]["gnustepConfig"] -is [System.Collections.IDictionary]) -and
      -not [string]::IsNullOrWhiteSpace([string]$backends["appimage"]["gnustepConfig"]["systemRoot"])) {
    return ((([string]$backends["appimage"]["gnustepConfig"]["systemRoot"]) -replace "\\", "/").TrimEnd("/"))
  }
  return $null
}

function Get-GpBundledThemeCandidatePaths {
  param(
    [Parameter(Mandatory = $true)]
    [string]$ThemeName,
    # With an AppImage systemRoot, its Library/Themes is a candidate too:
    # theme inputs are provisioned there.
    [System.Collections.IDictionary]$Manifest
  )

  $candidates = [System.Collections.Generic.List[string]]::new()
  $systemRoot = Get-GpAppImageSystemRoot -Manifest $Manifest
  if (-not [string]::IsNullOrWhiteSpace($systemRoot)) {
    $candidates.Add(("{0}/Library/Themes/{1}.theme" -f $systemRoot, $ThemeName)) | Out-Null
  }
  foreach ($candidate in @(
    (Join-Path "runtime/System/Library/Themes" ("{0}.theme" -f $ThemeName)),
    (Join-Path "runtime/lib/GNUstep/Themes" ("{0}.theme" -f $ThemeName)),
    (Join-Path "runtime/share/GNUstep/Themes" ("{0}.theme" -f $ThemeName))
  )) {
    if (-not $candidates.Contains(($candidate -replace "\\", "/"))) {
      $candidates.Add($candidate) | Out-Null
    }
  }

  return [string[]]@($candidates.ToArray())
}

function Get-GpThemeExecutableCandidates {
  param(
    [Parameter(Mandatory = $true)]
    [string]$ThemePath,
    [Parameter(Mandatory = $true)]
    [string]$ThemeName,
    [string]$Backend
  )

  if ($Backend -eq "msi") {
    return [string[]]@((Join-Path $ThemePath ("{0}.dll" -f $ThemeName)))
  }

  if ($Backend -eq "appimage") {
    return [string[]]@(
      (Join-Path $ThemePath $ThemeName),
      (Join-Path $ThemePath ("lib{0}.so" -f $ThemeName)),
      (Join-Path $ThemePath ("{0}.so" -f $ThemeName))
    )
  }

  return [string[]]@()
}

function Get-GpThemeBundleResourceInventory {
  param(
    [Parameter(Mandatory = $true)]
    [string]$ThemePath
  )

  if (-not (Test-Path $ThemePath)) {
    return @()
  }

  $rootLength = $ThemePath.TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar).Length
  $items = [System.Collections.Generic.List[string]]::new()
  foreach ($file in @(Get-ChildItem -Path $ThemePath -File -Recurse -ErrorAction SilentlyContinue)) {
    $relative = $file.FullName.Substring($rootLength).TrimStart([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    $items.Add(($relative -replace "\\", "/")) | Out-Null
  }

  return [string[]]@($items.ToArray() | Sort-Object)
}

# Why a themeInputs[].licenses[].file value is unusable, or $null. It is
# read from inside the theme's source checkout, so it must be relative and
# must not climb out of it.
function Get-GpThemeLicenseFileProblem {
  param(
    [Parameter(Mandatory = $true)]
    [string]$File
  )

  $normalized = $File -replace "\\", "/"
  if ([System.IO.Path]::IsPathRooted($File) -or $normalized.StartsWith("/") -or $normalized -match "^[A-Za-z]:") {
    return "must be relative to the theme's source checkout."
  }
  if (@($normalized -split "/") -contains "..") {
    return "must stay inside the theme's source checkout (no '..')."
  }
  if ([string]::IsNullOrWhiteSpace([System.IO.Path]::GetFileName($normalized))) {
    return "must name a file, not a directory."
  }
  return $null
}

# Where a theme's licence file goes in the stage (and so in the installed
# payload), relative to the stage root: <metadataRoot>/licenses/themes/<theme>/<file name>.
function Get-GpThemeLicenseStageRelativePath {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest,
    [Parameter(Mandatory = $true)]
    [string]$ThemeName,
    [Parameter(Mandatory = $true)]
    [string]$FileName
  )

  $payload = $Manifest["payload"]
  $metadataRootRelative = if (($payload -is [System.Collections.IDictionary]) -and $payload.Contains("metadataRoot") -and -not [string]::IsNullOrWhiteSpace([string]$payload["metadataRoot"])) {
    ([string]$payload["metadataRoot"] -replace "\\", "/").Trim("/")
  } else {
    "metadata"
  }
  $prefix = if ([string]::IsNullOrWhiteSpace($metadataRootRelative) -or $metadataRootRelative -eq ".") { "" } else { "$metadataRootRelative/" }
  return ("{0}licenses/themes/{1}/{2}" -f $prefix, $ThemeName, $FileName)
}

# Copies each of a theme input's licence files from its source checkout into
# the stage. Returns the stage-relative paths it wrote. Throws when a listed
# file is missing, so a required theme fails and an optional one warns.
function Copy-GpThemeLicensesToStage {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [psobject]$Theme,
    [Parameter(Mandatory = $true)]
    [string]$SourcePath
  )

  $stageRoot = Resolve-GpManifestPath -Context $Context -RelativePath $Context.Manifest["payload"]["stageRoot"]
  $written = [System.Collections.Generic.List[string]]::new()
  foreach ($license in @($Theme.Licenses)) {
    $sourceFile = Join-Path $SourcePath ($license.File -replace "/", [System.IO.Path]::DirectorySeparatorChar)
    if (-not (Test-Path -LiteralPath $sourceFile -PathType Leaf)) {
      throw ("licenses: {0} was not found in the theme's source ({1})." -f $license.File, $SourcePath)
    }
    $relative = Get-GpThemeLicenseStageRelativePath -Manifest $Context.Manifest -ThemeName ([string]$Theme.Name) -FileName ([string]$license.FileName)
    $destination = Resolve-GpPathRelativeToBase -BasePath $stageRoot -Path $relative
    Ensure-GpDirectory -Path (Split-Path -Parent $destination) | Out-Null
    Copy-Item -LiteralPath $sourceFile -Destination $destination -Force
    $written.Add($relative) | Out-Null
  }
  return @($written.ToArray())
}

# compliance.runtimeNotices-shaped entries for the licence files of the theme
# inputs that apply to Backend. Backends list them in THIRD-PARTY-NOTICES.txt
# next to the manifest's own entries and check each file is in the payload.
function Get-GpThemeLicenseNoticeEntries {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest,
    [Parameter(Mandatory = $true)]
    [string]$Backend
  )

  $entries = [System.Collections.Generic.List[hashtable]]::new()
  foreach ($theme in @(Get-GpThemeInputs -Manifest $Manifest -Backend $Backend -ActiveOnly)) {
    foreach ($license in @($theme.Licenses)) {
      $entry = @{
        name = [string]$license.Name
        source = $(if (-not [string]::IsNullOrWhiteSpace([string]$theme.Repo)) { "{0} ({1})" -f $theme.Repo, $license.File } else { "Theme {0}: {1}" -f $theme.Name, $license.File })
        stageRelativePath = Get-GpThemeLicenseStageRelativePath -Manifest $Manifest -ThemeName ([string]$theme.Name) -FileName ([string]$license.FileName)
      }
      if (-not [string]::IsNullOrWhiteSpace([string]$license.License)) {
        $entry["license"] = [string]$license.License
      }
      if (-not [string]::IsNullOrWhiteSpace([string]$theme.Ref)) {
        $entry["version"] = [string]$theme.Ref
      }
      $entries.Add($entry) | Out-Null
    }
  }
  return [hashtable[]]@($entries.ToArray())
}

function Get-GpThemePayloadReportRelativePath {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest
  )

  $payload = $Manifest["payload"]
  $metadataRootRelative = if ($payload.Contains("metadataRoot") -and -not [string]::IsNullOrWhiteSpace([string]$payload["metadataRoot"])) {
    [string]$payload["metadataRoot"]
  } else {
    "metadata"
  }

  return (Join-Path $metadataRootRelative "gnustep-packager-theme-report.json")
}

function Get-GpThemePayloadReportPath {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context
  )

  $stageRoot = Resolve-GpManifestPath -Context $Context -RelativePath $Context.Manifest["payload"]["stageRoot"]
  return Resolve-GpPathRelativeToBase -BasePath $stageRoot -Path (Get-GpThemePayloadReportRelativePath -Manifest $Context.Manifest)
}

function Get-GpProvisionedThemeNamesFromPayload {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest,
    [Parameter(Mandatory = $true)]
    [string]$PayloadRoot
  )

  $reportPath = Resolve-GpPathRelativeToBase -BasePath $PayloadRoot -Path (Get-GpThemePayloadReportRelativePath -Manifest $Manifest)
  if (-not (Test-Path $reportPath)) {
    return @()
  }

  try {
    $report = Get-GpJsonFile -Path $reportPath
    $names = [System.Collections.Generic.List[string]]::new()
    foreach ($theme in @($report["themes"])) {
      # A formatVersion 2 report (AppImage) also lists themes the app's own stage
      # script copied in, as origin "stage". Only provisioned themes count here;
      # a v1 entry has no origin and is always provisioned.
      if ($theme -is [System.Collections.IDictionary] -and $theme.Contains("origin") -and [string]$theme["origin"] -eq "stage") {
        continue
      }
      if ($theme -is [System.Collections.IDictionary] -and $theme.Contains("name") -and -not [string]::IsNullOrWhiteSpace([string]$theme["name"])) {
        $names.Add([string]$theme["name"]) | Out-Null
      }
    }
    return [string[]]@($names.ToArray())
  } catch {
    return @()
  }
}

function Get-GpThemeImageReferences {
  param(
    [Parameter(Mandatory = $true)]
    [string]$InfoPath
  )

  if (-not (Test-Path $InfoPath)) {
    return @()
  }

  $text = Get-Content -Raw -Path $InfoPath
  if ($text -notmatch "GSThemeImages") {
    return @()
  }

  $references = [System.Collections.Generic.List[string]]::new()
  foreach ($match in [regex]::Matches($text, "[A-Za-z0-9_.\-/]+\.png|[A-Za-z0-9_.\-/]+\.tiff|[A-Za-z0-9_.\-/]+\.jpg|[A-Za-z0-9_.\-/]+\.jpeg|[A-Za-z0-9_.\-/]+\.gif")) {
    $value = [string]$match.Value
    if (-not $references.Contains($value)) {
      $references.Add($value) | Out-Null
    }
  }

  return [string[]]@($references.ToArray())
}

function Test-GpThemeBundleStructure {
  param(
    [Parameter(Mandatory = $true)]
    [string]$ThemePath,
    [Parameter(Mandatory = $true)]
    [string]$ThemeName,
    [string]$Backend,
    [switch]$RequireResources
  )

  $lines = [System.Collections.Generic.List[string]]::new()
  $issues = [System.Collections.Generic.List[string]]::new()

  if (-not (Test-Path $ThemePath -PathType Container)) {
    $issues.Add("theme directory is missing") | Out-Null
    return [pscustomobject]@{
      Lines = @("MISSING theme directory: $ThemePath")
      Issues = @($issues.ToArray())
      Executable = $null
      InfoPath = $null
      Resources = @()
    }
  }

  $lines.Add(("OK      theme directory: {0}" -f $ThemePath)) | Out-Null
  $executable = $null
  $executableCandidates = @(Get-GpThemeExecutableCandidates -ThemePath $ThemePath -ThemeName $ThemeName -Backend $Backend)
  if ($executableCandidates.Count -gt 0) {
    foreach ($candidate in $executableCandidates) {
      if (Test-Path $candidate -PathType Leaf) {
        $executable = $candidate
        break
      }
    }

    if ([string]::IsNullOrWhiteSpace($executable)) {
      $issues.Add(("theme executable is missing; checked {0}" -f ([string]::Join(", ", $executableCandidates)))) | Out-Null
    } else {
      $lines.Add(("OK      theme executable: {0}" -f $executable)) | Out-Null
    }
  }

  $resourcesRoot = Join-Path $ThemePath "Resources"
  $infoPath = Join-Path $resourcesRoot "Info-gnustep.plist"
  if (Test-Path $resourcesRoot -PathType Container) {
    if (Test-Path $infoPath -PathType Leaf) {
      $lines.Add(("OK      theme info: {0}" -f $infoPath)) | Out-Null
      $infoText = Get-Content -Raw -Path $infoPath
      if ($infoText -match "NSExecutable" -and $infoText -notmatch [regex]::Escape($ThemeName)) {
        $issues.Add("Resources/Info-gnustep.plist declares NSExecutable metadata that does not mention the theme name") | Out-Null
      }
      if ($infoText -match "NSPrincipalClass" -and [string]::IsNullOrWhiteSpace(($infoText -replace "(?s).*NSPrincipalClass.*", "$&"))) {
        $issues.Add("Resources/Info-gnustep.plist contains empty NSPrincipalClass metadata") | Out-Null
      }
      foreach ($reference in @(Get-GpThemeImageReferences -InfoPath $infoPath)) {
        # GNUstep looks theme images up in Resources/ThemeImages (-[NSImage _pathForThemeImage...]),
        # so a bare name such as GSRadio.png lives there; a reference may also be a path under Resources.
        $candidate = Join-Path $resourcesRoot $reference
        if (-not (Test-Path $candidate -PathType Leaf)) {
          $candidate = Join-Path (Join-Path $resourcesRoot "ThemeImages") $reference
        }
        if (-not (Test-Path $candidate -PathType Leaf)) {
          $issues.Add(("GSThemeImages resource is missing: {0}" -f $reference)) | Out-Null
        } else {
          $lines.Add(("OK      theme image: {0}" -f $reference)) | Out-Null
        }
      }
    } else {
      $issues.Add("Resources/Info-gnustep.plist is missing") | Out-Null
    }
  } elseif ($RequireResources) {
    $issues.Add("Resources/Info-gnustep.plist is missing") | Out-Null
  }

  $resources = @(Get-GpThemeBundleResourceInventory -ThemePath $ThemePath)
  return [pscustomobject]@{
    Lines = @($lines.ToArray())
    Issues = @($issues.ToArray())
    Executable = $executable
    InfoPath = $(if (Test-Path $infoPath -PathType Leaf) { $infoPath } else { $null })
    Resources = [string[]]@($resources)
  }
}

function Find-GpBundledThemePath {
  param(
    [Parameter(Mandatory = $true)]
    [string]$PayloadRoot,
    [Parameter(Mandatory = $true)]
    [string]$ThemeName,
    [System.Collections.IDictionary]$Manifest
  )

  foreach ($candidate in @(Get-GpBundledThemeCandidatePaths -ThemeName $ThemeName -Manifest $Manifest)) {
    $candidatePath = Resolve-GpPathRelativeToBase -BasePath $PayloadRoot -Path $candidate
    if (Test-Path $candidatePath -PathType Container) {
      return $candidatePath
    }
  }

  return $null
}

function Get-GpDefaultThemeContractValue {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [AllowNull()]
    [string]$DeclaredValue
  )

  if (-not [string]::IsNullOrWhiteSpace($DeclaredValue)) {
    return $DeclaredValue
  }

  $launch = Get-GpLaunchContract -Context $Context
  if ($launch.Environment.ContainsKey("GSTheme") -and -not [string]::IsNullOrWhiteSpace([string]$launch.Environment["GSTheme"]["value"])) {
    return [string]$launch.Environment["GSTheme"]["value"]
  }

  return $null
}

# Payload limits a validation section declares: file-name patterns that must
# not appear (a library the payload should never pull in, such as FFmpeg)
# and a size budget for the whole tree.
function Get-GpPayloadPolicy {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [ValidateSet("packageContract", "installedResult")]
    [string]$SectionName
  )

  $section = Get-GpValidationSection -Manifest $Context.Manifest -SectionName $SectionName
  $forbidden = [string[]]@($section["forbiddenFiles"] | Where-Object { $_ -is [string] -and -not [string]::IsNullOrWhiteSpace([string]$_) })
  $maxBytes = $null
  if ($section.Contains("maxPayloadBytes") -and $null -ne $section["maxPayloadBytes"]) {
    $maxBytes = [long]$section["maxPayloadBytes"]
  }

  return [pscustomobject]@{
    ForbiddenFiles = $forbidden
    MaxPayloadBytes = $maxBytes
  }
}

function Format-GpByteCount {
  param(
    [Parameter(Mandatory = $true)]
    [long]$Bytes
  )

  return [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, "{0:N1} MB ({1} bytes)", ($Bytes / 1MB), $Bytes)
}

# Checks a payload tree against a payload policy. A pattern without '/'
# matches file names; one with '/' matches paths relative to the root. Both
# are wildcard patterns, matched without regard to case. Symbolic links are
# matched by name but not counted toward the size.
function Test-GpPayloadPolicy {
  param(
    [Parameter(Mandatory = $true)]
    [string]$RootPath,
    [Parameter(Mandatory = $true)]
    [psobject]$Policy
  )

  $lines = [System.Collections.Generic.List[string]]::new()
  $issues = [System.Collections.Generic.List[string]]::new()
  if (@($Policy.ForbiddenFiles).Count -eq 0 -and $null -eq $Policy.MaxPayloadBytes) {
    return [pscustomobject]@{ Lines = [string[]]@(); Issues = [string[]]@() }
  }

  if (-not (Test-Path -LiteralPath $RootPath)) {
    $message = ("MISSING payload root for payload checks: {0}" -f $RootPath)
    return [pscustomobject]@{ Lines = [string[]]@($message); Issues = [string[]]@($message) }
  }

  $rootFull = [System.IO.Path]::GetFullPath($RootPath).TrimEnd([char[]]@('/', '\'))
  $files = @(Get-ChildItem -LiteralPath $rootFull -Recurse -File -Force -ErrorAction SilentlyContinue)
  $totalBytes = [long]0
  $entries = [System.Collections.Generic.List[psobject]]::new()
  foreach ($file in $files) {
    $relative = $file.FullName.Substring($rootFull.Length).TrimStart([char[]]@('/', '\')).Replace('\', '/')
    $entries.Add([pscustomobject]@{ Name = $file.Name; Relative = $relative }) | Out-Null
    if ([string]::IsNullOrEmpty([string]$file.LinkType)) {
      $totalBytes += [long]$file.Length
    }
  }

  foreach ($pattern in @($Policy.ForbiddenFiles)) {
    $matchPath = $pattern.Contains('/')
    $hits = @($entries | Where-Object { $(if ($matchPath) { $_.Relative } else { $_.Name }) -like $pattern } | ForEach-Object { $_.Relative } | Sort-Object)
    if ($hits.Count -eq 0) {
      $lines.Add(("OK      forbidden:{0} -> none" -f $pattern)) | Out-Null
      continue
    }

    $shown = @($hits | Select-Object -First 10)
    $more = if ($hits.Count -gt $shown.Count) { (", and {0} more" -f ($hits.Count - $shown.Count)) } else { "" }
    $message = ("FORBIDDEN {0} -> {1}{2}" -f $pattern, [string]::Join(", ", $shown), $more)
    $lines.Add($message) | Out-Null
    $issues.Add($message) | Out-Null
  }

  if ($null -ne $Policy.MaxPayloadBytes) {
    if ($totalBytes -gt [long]$Policy.MaxPayloadBytes) {
      $largest = @($files | Where-Object { [string]::IsNullOrEmpty([string]$_.LinkType) } | Sort-Object Length -Descending | Select-Object -First 5 | ForEach-Object {
        ("{0} ({1:N1} MB)" -f $_.FullName.Substring($rootFull.Length).TrimStart([char[]]@('/', '\')).Replace('\', '/'), ($_.Length / 1MB))
      })
      $message = ("OVERSIZE payload is {0}, over the {1} budget; largest files: {2}" -f (Format-GpByteCount -Bytes $totalBytes), (Format-GpByteCount -Bytes ([long]$Policy.MaxPayloadBytes)), [string]::Join(", ", $largest))
      $lines.Add($message) | Out-Null
      $issues.Add($message) | Out-Null
    } else {
      $lines.Add(("OK      payload size {0} within the {1} budget" -f (Format-GpByteCount -Bytes $totalBytes), (Format-GpByteCount -Bytes ([long]$Policy.MaxPayloadBytes)))) | Out-Null
    }
  }

  return [pscustomobject]@{
    Lines = [string[]]@($lines.ToArray())
    Issues = [string[]]@($issues.ToArray())
  }
}

# A backend's size budget for its artifact (backends.<name>.validation.
# maxArtifactBytes), or $null when it sets none.
function Get-GpArtifactSizeBudget {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest,
    [Parameter(Mandatory = $true)]
    [string]$Backend
  )

  if ($Manifest.Contains("backends") -and ($Manifest["backends"] -is [System.Collections.IDictionary]) -and
      $Manifest["backends"].Contains($Backend) -and ($Manifest["backends"][$Backend] -is [System.Collections.IDictionary])) {
    $backendSection = $Manifest["backends"][$Backend]
    if ($backendSection.Contains("validation") -and ($backendSection["validation"] -is [System.Collections.IDictionary]) -and
        $backendSection["validation"].Contains("maxArtifactBytes") -and $null -ne $backendSection["validation"]["maxArtifactBytes"]) {
      return [long]$backendSection["validation"]["maxArtifactBytes"]
    }
  }

  return $null
}

# Throws when the artifact is over its backend's size budget.
function Assert-GpArtifactSizeBudget {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest,
    [Parameter(Mandatory = $true)]
    [string]$Backend,
    [Parameter(Mandatory = $true)]
    [string]$ArtifactPath
  )

  $budget = Get-GpArtifactSizeBudget -Manifest $Manifest -Backend $Backend
  if ($null -eq $budget) {
    return $null
  }

  $size = [long](Get-Item -LiteralPath $ArtifactPath).Length
  if ($size -gt $budget) {
    throw ("{0} artifact is {1}, over the backends.{2}.validation.maxArtifactBytes budget of {3}: {4}" -f $Backend, (Format-GpByteCount -Bytes $size), $Backend, (Format-GpByteCount -Bytes $budget), $ArtifactPath)
  }

  return ("OK      artifact size {0} within the {1} budget" -f (Format-GpByteCount -Bytes $size), (Format-GpByteCount -Bytes $budget))
}

function Invoke-GpPackageContractAssertions {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [ValidateSet("stage", "package", "installed")]
    [string]$Scope,
    [string]$Backend,
    [string]$RootPath,
    [string]$LogPath,
    [switch]$Append
  )

  $manifest = $Context.Manifest
  $payload = $manifest["payload"]
  $launch = Get-GpLaunchContract -Context $Context
  $sectionName = if ($Scope -eq "installed") { "installedResult" } else { "packageContract" }
  $lines = [System.Collections.Generic.List[string]]::new()
  $issues = [System.Collections.Generic.List[string]]::new()
  $declarations = @(Get-GpPackageContractDeclarations -Context $Context -SectionName $sectionName -Backend $Backend)
  $payloadRoot = if ($Scope -eq "stage") { $launch.StageRoot } elseif (-not [string]::IsNullOrWhiteSpace($Backend)) { Get-GpAppPayloadRoot -RootPath $RootPath -Backend $Backend } else { $RootPath }
  $phaseLabel = if ($Scope -eq "stage") { "stage contract" } elseif ($Scope -eq "package") { "$Backend package contract" } else { "$Backend installed-result contract" }
  $provisionedThemeNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
  foreach ($provisionedThemeName in @(Get-GpProvisionedThemeNamesFromPayload -Manifest $manifest -PayloadRoot $payloadRoot)) {
    $null = $provisionedThemeNames.Add([string]$provisionedThemeName)
  }

  foreach ($entry in @($declarations)) {
    $label = if (-not [string]::IsNullOrWhiteSpace([string]$entry.Name)) { $entry.Name } else { $entry.Kind }
    switch ($entry.Kind) {
      "bundled-theme" {
        $bundledThemeLabel = ("bundled-theme:{0}" -f $entry.Name)
        $candidatePaths = [System.Collections.Generic.List[string]]::new()
        $matchedPaths = [System.Collections.Generic.List[string]]::new()
        foreach ($candidate in @(Get-GpBundledThemeCandidatePaths -ThemeName $entry.Name -Manifest $manifest)) {
          $candidatePath = Resolve-GpPathRelativeToBase -BasePath $payloadRoot -Path $candidate
          $candidatePaths.Add($candidatePath) | Out-Null
          if (Test-Path $candidatePath) {
            $matchedPaths.Add($candidatePath) | Out-Null
          }
        }

        if ($matchedPaths.Count -gt 0) {
          $lines.Add(("OK      {0} [{1}] -> matched {2}" -f $bundledThemeLabel, $entry.Source, ([string]::Join(", ", @($matchedPaths.ToArray()))))) | Out-Null
          $themeInput = Get-GpThemeInputByName -Manifest $manifest -Name ([string]$entry.Name) -Backend $Backend
          $requiresThemeResources = ([bool]$entry.StrictTheme) -or $provisionedThemeNames.Contains([string]$entry.Name) -or ($null -ne $themeInput -and ($themeInput.Required -or $themeInput.Default))
          $structure = Test-GpThemeBundleStructure -ThemePath $matchedPaths[0] -ThemeName $entry.Name -Backend $Backend -RequireResources:$requiresThemeResources
          foreach ($structureLine in @($structure.Lines)) {
            $lines.Add($structureLine) | Out-Null
          }
          foreach ($structureIssue in @($structure.Issues)) {
            $message = ("INVALID {0} [{1}] -> {2}" -f $bundledThemeLabel, $entry.Source, $structureIssue)
            $lines.Add($message) | Out-Null
            $issues.Add($message) | Out-Null
          }
        } else {
          $message = ("MISSING {0} [{1}] -> checked {2}" -f $bundledThemeLabel, $entry.Source, ([string]::Join(", ", @($candidatePaths.ToArray()))))
          $lines.Add($message) | Out-Null
          $issues.Add($message) | Out-Null
        }
      }

      "theme-resource" {
        $themeName = if (-not [string]::IsNullOrWhiteSpace([string]$entry.Theme)) { [string]$entry.Theme } else { [string]$entry.Name }
        $themePath = Find-GpBundledThemePath -PayloadRoot $payloadRoot -ThemeName $themeName -Manifest $manifest
        if ([string]::IsNullOrWhiteSpace($themePath)) {
          $message = ("MISSING theme-resource:{0}:{1} [{2}] -> no bundled theme found" -f $themeName, $entry.Path, $entry.Source)
          $lines.Add($message) | Out-Null
          $issues.Add($message) | Out-Null
          continue
        }

        $resourcePath = Resolve-GpPathRelativeToBase -BasePath $themePath -Path $entry.Path
        if (Test-Path $resourcePath -PathType Leaf) {
          $lines.Add(("OK      theme-resource:{0}:{1} -> {2}" -f $themeName, $entry.Path, $resourcePath)) | Out-Null
        } else {
          $message = ("MISSING theme-resource:{0}:{1} [{2}] -> {3}" -f $themeName, $entry.Path, $entry.Source, $resourcePath)
          $lines.Add($message) | Out-Null
          $issues.Add($message) | Out-Null
        }
      }

      "metadata-file" {
        $path = Resolve-GpPathRelativeToBase -BasePath $payloadRoot -Path $entry.Path
        if (Test-Path $path) {
          $lines.Add(("OK      {0}: {1}" -f $label, $path)) | Out-Null
        } else {
          $message = ("MISSING {0}: {1}" -f $label, $path)
          $lines.Add($message) | Out-Null
          $issues.Add($message) | Out-Null
        }
      }

      "updater-helper" {
        $matches = [System.Collections.Generic.List[string]]::new()
        foreach ($candidate in @(Get-GpUpdaterHelperCandidates -EntryRelativePath $launch.EntryRelativePath)) {
          $candidatePath = Resolve-GpPathRelativeToBase -BasePath $payloadRoot -Path $candidate
          if (Test-Path $candidatePath) {
            $matches.Add($candidatePath) | Out-Null
          }
        }

        if ($matches.Count -gt 0) {
          $lines.Add(("OK      {0}: {1}" -f $label, ([string]::Join(", ", @($matches.ToArray()))))) | Out-Null
        } else {
          $message = ("MISSING {0}: no updater helper found near {1}" -f $label, $launch.EntryRelativePath)
          $lines.Add($message) | Out-Null
          $issues.Add($message) | Out-Null
        }
      }

      "notice-report" {
        if ($Scope -eq "stage") {
          $lines.Add(("SKIP    {0}: generated during packaging" -f $label)) | Out-Null
          continue
        }

        $reportPath = Resolve-GpPathRelativeToBase -BasePath $payloadRoot -Path (Get-GpNoticeReportRelativePath -Manifest $manifest -Backend $Backend)
        if (Test-Path $reportPath) {
          $lines.Add(("OK      {0}: {1}" -f $label, $reportPath)) | Out-Null
        } else {
          $message = ("MISSING {0}: {1}" -f $label, $reportPath)
          $lines.Add($message) | Out-Null
          $issues.Add($message) | Out-Null
        }
      }

      "update-runtime-config" {
        if ($Scope -eq "stage") {
          $lines.Add(("SKIP    {0}: generated during packaging" -f $label)) | Out-Null
          continue
        }

        $configPath = Resolve-GpPathRelativeToBase -BasePath $payloadRoot -Path (Get-GpUpdateRuntimeConfigRelativePath -MetadataRootRelative ([string]$payload["metadataRoot"]))
        if (Test-Path $configPath) {
          $lines.Add(("OK      {0}: {1}" -f $label, $configPath)) | Out-Null
        } else {
          $message = ("MISSING {0}: {1}" -f $label, $configPath)
          $lines.Add($message) | Out-Null
          $issues.Add($message) | Out-Null
        }
      }

      "default-theme" {
        $themeValue = Get-GpDefaultThemeContractValue -Context $Context -DeclaredValue $entry.Value
        if ([string]::IsNullOrWhiteSpace($themeValue)) {
          $message = ("MISSING {0}: no theme value is available from the manifest contract" -f $label)
          $lines.Add($message) | Out-Null
          $issues.Add($message) | Out-Null
          continue
        }

        if ($Scope -eq "stage") {
          $themeEntry = $launch.Environment["GSTheme"]
          $actualValue = if ($null -ne $themeEntry) { [string]$themeEntry["value"] } else { $null }
          $actualPolicy = if ($null -ne $themeEntry) { [string]$themeEntry["policy"] } else { $null }
          if (($actualValue -eq $themeValue) -and ($actualPolicy -eq "ifUnset")) {
            $lines.Add(("OK      {0}: launch.env.GSTheme={1} (ifUnset)" -f $label, $themeValue)) | Out-Null
          } else {
            $message = ("MISSING {0}: expected launch.env.GSTheme={1} with policy ifUnset" -f $label, $themeValue)
            $lines.Add($message) | Out-Null
            $issues.Add($message) | Out-Null
          }
          continue
        }

        if ($Backend -eq "msi") {
          $config = Get-GpMsiConfig -Context $Context
          $configPath = Join-Path $RootPath $config.LauncherConfigName
          $configText = if (Test-Path $configPath) { Get-Content -Raw -Path $configPath } else { "" }
          $envPattern = [regex]::Escape(("env=ifUnset|GSTheme={0}" -f $themeValue))
          $seedPattern = [regex]::Escape(("appDefault=GSTheme=""{0}""" -f $themeValue))
          if (($configText -match $envPattern) -and ($configText -match $seedPattern)) {
            $lines.Add(("OK      {0}: {1}" -f $label, $configPath)) | Out-Null
          } else {
            $message = ("MISSING {0}: launcher config does not preserve both GSTheme env fallback and seeded GSTheme default at {1}" -f $label, $configPath)
            $lines.Add($message) | Out-Null
            $issues.Add($message) | Out-Null
          }
        } elseif ($Backend -eq "appimage") {
          $appRunPath = Join-Path $RootPath "AppRun"
          $appRunText = if (Test-Path $appRunPath) { Get-Content -Raw -Path $appRunPath } else { "" }
          $policyPattern = 'if \[ -z "\$\{GSTheme\+x\}" \]; then'
          $valuePattern = [regex]::Escape(("export GSTheme=""{0}""" -f $themeValue))
          $seedPattern = ('write ".+" "GSTheme" "\\"' + [regex]::Escape($themeValue) + '\\""')
          $toolPattern = 'APP_DEFAULTS_TOOL='
          if (($appRunText -match $policyPattern) -and ($appRunText -match $valuePattern) -and ($appRunText -match $toolPattern) -and ($appRunText -match $seedPattern)) {
            $lines.Add(("OK      {0}: {1}" -f $label, $appRunPath)) | Out-Null
          } else {
            $message = ("MISSING {0}: AppRun does not preserve both GSTheme env fallback and seeded GSTheme default at {1}" -f $label, $appRunPath)
            $lines.Add($message) | Out-Null
            $issues.Add($message) | Out-Null
          }
        }
      }
    }
  }

  foreach ($relativePath in @(Get-GpValidationRelativePaths -Context $Context -SectionName $sectionName)) {
    if ($Scope -eq "stage") {
      continue
    }

    $path = Resolve-GpPathRelativeToBase -BasePath $RootPath -Path $relativePath
    if (Test-Path $path) {
      $lines.Add(("OK      path:{0} -> {1}" -f $relativePath, $path)) | Out-Null
    } else {
      $message = ("MISSING path:{0} -> {1}" -f $relativePath, $path)
      $lines.Add($message) | Out-Null
      $issues.Add($message) | Out-Null
    }
  }

  $payloadPolicy = Get-GpPayloadPolicy -Context $Context -SectionName $sectionName
  $policyResult = Test-GpPayloadPolicy -RootPath $payloadRoot -Policy $payloadPolicy
  foreach ($line in @($policyResult.Lines)) {
    $lines.Add($line) | Out-Null
  }
  foreach ($issue in @($policyResult.Issues)) {
    $issues.Add($issue) | Out-Null
  }

  if (-not [string]::IsNullOrWhiteSpace($LogPath)) {
    if ($Append -and (Test-Path $LogPath)) {
      Add-Content -Path $LogPath -Value ""
      Add-Content -Path $LogPath -Value ("[{0}]" -f $phaseLabel)
      Add-Content -Path $LogPath -Value @($lines.ToArray())
    } else {
      Set-Content -Path $LogPath -Value @($lines.ToArray())
    }
  }

  return [pscustomobject]@{
    Scope = $Scope
    Backend = $Backend
    Lines = [string[]]@($lines.ToArray())
    Issues = [string[]]@($issues.ToArray())
    HasIssues = [bool]($issues.Count -gt 0)
  }
}

function Get-GpValidationPlan {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context
  )

  $manifest = $Context.Manifest
  $payload = $manifest["payload"]
  $validation = $manifest["validation"]
  $launchContract = Get-GpLaunchContract -Context $Context
  $stageRoot = $launchContract.StageRoot

  $requiredPaths = [System.Collections.Generic.List[psobject]]::new()
  $requiredPaths.Add([pscustomobject]@{ Label = "stageRoot"; Path = $stageRoot }) | Out-Null
  $requiredPaths.Add([pscustomobject]@{ Label = "appRoot"; Path = Resolve-GpPathRelativeToBase -BasePath $stageRoot -Path $payload["appRoot"] }) | Out-Null
  $requiredPaths.Add([pscustomobject]@{ Label = "runtimeRoot"; Path = Resolve-GpPathRelativeToBase -BasePath $stageRoot -Path $payload["runtimeRoot"] }) | Out-Null
  $requiredPaths.Add([pscustomobject]@{ Label = "metadataRoot"; Path = Resolve-GpPathRelativeToBase -BasePath $stageRoot -Path $payload["metadataRoot"] }) | Out-Null
  $requiredPaths.Add([pscustomobject]@{ Label = "entry"; Path = $launchContract.EntryPath }) | Out-Null

  foreach ($path in $launchContract.PathPrepend) {
    $requiredPaths.Add([pscustomobject]@{
      Label = "pathPrepend:$path"
      Path  = Resolve-GpPathRelativeToBase -BasePath $stageRoot -Path $path
    }) | Out-Null
  }

  foreach ($path in $launchContract.ResourceRoots) {
    $requiredPaths.Add([pscustomobject]@{
      Label = "resourceRoot:$path"
      Path  = Resolve-GpPathRelativeToBase -BasePath $stageRoot -Path $path
    }) | Out-Null
  }

  foreach ($path in @($validation["smoke"]["requiredPaths"])) {
    if (-not [string]::IsNullOrWhiteSpace($path)) {
      $resolvedPath = Resolve-GpPathRelativeToBase -BasePath $stageRoot -Path $path
      $isPattern = Test-GpWildcardPathPattern -Path $path
      $requiredPaths.Add([pscustomobject]@{
        Label = "smoke:$path"
        Path  = $resolvedPath
        IsPattern = [bool]$isPattern
        Pattern = $(if ($isPattern) { $path } else { $null })
      }) | Out-Null
    }
  }

  $stayAliveSeconds = 5
  if ($validation["smoke"].ContainsKey("stayAliveSeconds") -and $null -ne $validation["smoke"]["stayAliveSeconds"]) {
    $stayAliveSeconds = [int]$validation["smoke"]["stayAliveSeconds"]
  }

  return [pscustomobject]@{
    Kind           = [string]$validation["smoke"]["kind"]
    Enabled        = [bool]$validation["smoke"]["enabled"]
    TimeoutSeconds = [int]$validation["smoke"]["timeoutSeconds"]
    StayAliveSeconds = $stayAliveSeconds
    RetainLogs     = [bool]$validation["logs"]["retainOnSuccess"]
    RequiredPaths  = @($requiredPaths.ToArray())
  }
}

function Get-GpArtifactPlan {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [string]$Backend
  )

  $manifest = $Context.Manifest
  $package = $manifest["package"]
  $backendConfig = $manifest["backends"][$Backend]
  $outputPaths = Get-GpOutputPaths -Context $Context
  $artifactPattern = [string]$backendConfig["artifactNamePattern"]
  $tokens = @{
    name = $package["name"]
    version = $package["version"]
    packageId = $package["id"]
    backend = $Backend
  }
  if ($artifactPattern.Contains("{arch}")) {
    $tokens["arch"] = Get-GpBackendArchitecture -Backend $Backend -Manifest $manifest
  }
  $artifactName = Resolve-GpPatternTokens -Pattern $artifactPattern -Tokens $tokens

  return [pscustomobject]@{
    Backend      = $Backend
    ArtifactName = $artifactName
    ArtifactPath = Join-Path $outputPaths.PackageRoot $artifactName
    OutputRoot   = $outputPaths.PackageRoot
  }
}

function Invoke-GpShellCommand {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Invocation,
    [Parameter(Mandatory = $true)]
    [string]$WorkingDirectory,
    [Parameter(Mandatory = $true)]
    [string]$LogPath,
    # Variables for the command's environment; an empty value removes one.
    [System.Collections.IDictionary]$Environment = @{},
    [switch]$DryRun
  )

  Ensure-GpDirectory -Path (Split-Path -Parent $LogPath) | Out-Null
  Set-Content -Path $LogPath -Value ("[{0}] shell={1}" -f (Get-Date).ToString("o"), $Invocation.ShellKind)

  if ($DryRun) {
    return [pscustomobject]@{
      FilePath = $Invocation.FilePath
      ArgumentList = [string[]]$Invocation.ArgumentList
      WorkingDirectory = $WorkingDirectory
      LogPath = $LogPath
      DryRun = $true
    }
  }

  Push-Location $WorkingDirectory
  $previousPath = $env:PATH
  try {
    $env:PATH = Get-GpShellCommandPath -Invocation $Invocation
    $argumentList = @($Invocation.ArgumentList)
    $streamRoot = Split-Path -Parent $LogPath
    $streamId = [guid]::NewGuid().ToString("N")
    $stdoutPath = Join-Path $streamRoot ("{0}.stdout.tmp" -f $streamId)
    $stderrPath = Join-Path $streamRoot ("{0}.stderr.tmp" -f $streamId)

    try {
      # Native Windows toolchains regularly emit warnings on stderr even when the
      # process succeeds. Capture both streams as plain text and use only the
      # native exit code as the success/failure signal. ProcessStartInfo keeps
      # the argument vector intact; Start-Process flattens complex shell command
      # arguments on some PowerShell hosts.
      $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
      $startInfo.FileName = $Invocation.FilePath
      $startInfo.WorkingDirectory = $WorkingDirectory
      $startInfo.UseShellExecute = $false
      $startInfo.RedirectStandardOutput = $true
      $startInfo.RedirectStandardError = $true
      foreach ($argument in $argumentList) {
        $startInfo.ArgumentList.Add([string]$argument) | Out-Null
      }
      foreach ($name in $Environment.Keys) {
        $value = [string]$Environment[$name]
        if ([string]::IsNullOrEmpty($value)) {
          $startInfo.Environment.Remove($name) | Out-Null
        } else {
          $startInfo.Environment[$name] = $value
        }
      }

      $process = [System.Diagnostics.Process]::new()
      $process.StartInfo = $startInfo
      if (-not $process.Start()) {
        throw "Failed to start command: $($Invocation.FilePath)"
      }

      $stdoutTask = $process.StandardOutput.ReadToEndAsync()
      $stderrTask = $process.StandardError.ReadToEndAsync()
      $process.WaitForExit()
      $exitCode = [int]$process.ExitCode

      Set-Content -Path $stdoutPath -Value $stdoutTask.GetAwaiter().GetResult()
      Set-Content -Path $stderrPath -Value $stderrTask.GetAwaiter().GetResult()

      foreach ($path in @($stdoutPath, $stderrPath)) {
        if (-not (Test-Path $path)) {
          continue
        }

        $lines = @(Get-Content -Path $path)
        if ($lines.Count -eq 0) {
          continue
        }

        Add-Content -Path $LogPath -Value $lines
        foreach ($line in $lines) {
          Write-Host $line
        }
      }
    } finally {
      foreach ($path in @($stdoutPath, $stderrPath)) {
        if (Test-Path $path) {
          Remove-Item -Force $path
        }
      }
    }
  } finally {
    $env:PATH = $previousPath
    Pop-Location
  }

  if ($exitCode -ne 0) {
    throw "Command failed with exit code $exitCode. See log: $LogPath"
  }

  return [pscustomobject]@{
    ExitCode = $exitCode
    WorkingDirectory = $WorkingDirectory
    LogPath = $LogPath
    DryRun = $false
  }
}

function Invoke-GpGitCommand {
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$ArgumentList,
    [string]$WorkingDirectory
  )

  $git = Get-Command git -ErrorAction SilentlyContinue
  if ($null -eq $git -or [string]::IsNullOrWhiteSpace([string]$git.Source)) {
    throw "git was not found. Theme inputs that use repo require git."
  }

  $result = Invoke-GpCapturedProcess -FilePath ([string]$git.Source) -ArgumentList @($ArgumentList) -WorkingDirectory $WorkingDirectory
  if ($result.ExitCode -ne 0) {
    $detail = @($result.StdOut, $result.StdErr) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    throw ("git {0} failed. {1}" -f ([string]::Join(" ", @($ArgumentList))), ([string]::Join(" ", $detail)).Trim())
  }

  return $result
}

function Resolve-GpThemeSourcePath {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [psobject]$Theme,
    [string]$SourceRoot,
    [switch]$DryRun
  )

  if (-not [string]::IsNullOrWhiteSpace([string]$Theme.WorkspacePath)) {
    return Resolve-GpManifestPath -Context $Context -RelativePath ([string]$Theme.WorkspacePath)
  }

  $path = Join-Path $SourceRoot $Theme.Name
  if ($DryRun) {
    return $path
  }

  if (-not (Test-Path $path)) {
    Invoke-GpGitCommand -ArgumentList @("clone", "--", [string]$Theme.Repo, $path) | Out-Null
  }

  if (-not [string]::IsNullOrWhiteSpace([string]$Theme.Ref)) {
    Invoke-GpGitCommand -WorkingDirectory $path -ArgumentList @("fetch", "--tags", "--prune") | Out-Null
    Invoke-GpGitCommand -WorkingDirectory $path -ArgumentList @("checkout", [string]$Theme.Ref, "--") | Out-Null
  }

  return $path
}

function Get-GpGitResolvedCommit {
  param(
    [string]$Path
  )

  if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path (Join-Path $Path ".git"))) {
    return $null
  }

  try {
    $result = Invoke-GpGitCommand -WorkingDirectory $Path -ArgumentList @("rev-parse", "HEAD")
    return $result.StdOut.Trim()
  } catch {
    return $null
  }
}

function Get-GpThemeBuildShellConfig {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [psobject]$Theme,
    [Parameter(Mandatory = $true)]
    [string]$InstallRoot,
    [string]$Backend
  )

  $manifestShell = $Context.Manifest["pipeline"]["shell"]
  $targetPlatform = Get-GpThemeTargetPlatform -Backend $Backend
  $shell = if ($manifestShell["kind"] -eq "msys2-bash" -or $targetPlatform -ne "windows") {
    Copy-GpValue -Value $manifestShell
  } else {
    $shell = @{
      kind = "msys2-bash"
      bootstrapCommands = @()
      environment = @{}
    }
    if ($manifestShell.Contains("msysRoot")) {
      $shell["msysRoot"] = [string]$manifestShell["msysRoot"]
    }
    $shell
  }

  if (-not $shell.Contains("environment") -or -not ($shell["environment"] -is [System.Collections.IDictionary])) {
    $shell["environment"] = @{}
  }

  foreach ($key in @($Theme.BuildEnvironment.Keys)) {
    $shell["environment"][$key] = [string]$Theme.BuildEnvironment[$key]
  }

  $installRootForShell = if ($shell["kind"] -in @("bash", "sh", "msys2-bash")) {
    Convert-GpNativePathToPosix -Path $InstallRoot
  } else {
    $InstallRoot
  }
  $shell["environment"]["GNUSTEP_HOME"] = $installRootForShell

  if (-not $shell["environment"].Contains("CC")) { $shell["environment"]["CC"] = "clang" }
  if (-not $shell["environment"].Contains("OBJC_CC")) { $shell["environment"]["OBJC_CC"] = "clang" }
  if (-not $shell["environment"].Contains("CXX")) { $shell["environment"]["CXX"] = "clang++" }
  if (-not $shell["environment"].Contains("OBJCXX")) { $shell["environment"]["OBJCXX"] = "clang++" }
  if ($targetPlatform -eq "windows") {
    if (-not $shell["environment"].Contains("CFLAGS")) { $shell["environment"]["CFLAGS"] = "-DHAVE_MODE_T=1" }
    if (-not $shell["environment"].Contains("OBJCFLAGS")) { $shell["environment"]["OBJCFLAGS"] = "-DHAVE_MODE_T=1" }
    # gnustep-make replaces CFLAGS/OBJCFLAGS from its own configuration but appends to these, which
    # is how the gnustep CLI passes HAVE_MODE_T: without it, MSYS2 CLANG64's libdispatch headers
    # redefine mode_t and every theme fails to compile.
    if (-not $shell["environment"].Contains("ADDITIONAL_OBJCFLAGS")) { $shell["environment"]["ADDITIONAL_OBJCFLAGS"] = "-DHAVE_MODE_T=1" }
    if (-not $shell["environment"].Contains("ADDITIONAL_CPPFLAGS")) { $shell["environment"]["ADDITIONAL_CPPFLAGS"] = "-DHAVE_MODE_T=1" }
  }
  if (-not $shell["environment"].Contains("GNUSTEP_MAKEFILES")) {
    if (-not [string]::IsNullOrWhiteSpace($env:GNUSTEP_MAKEFILES)) {
      $shell["environment"]["GNUSTEP_MAKEFILES"] = $env:GNUSTEP_MAKEFILES
    } elseif ($targetPlatform -ne "windows" -and (Get-Command gnustep-config -ErrorAction SilentlyContinue)) {
      # A Linux toolchain on PATH (a gnustep-cli-new install, /usr/GNUstep) without GNUstep.sh sourced.
      $makefiles = & gnustep-config --variable=GNUSTEP_MAKEFILES 2>$null
      if (-not [string]::IsNullOrWhiteSpace([string]$makefiles)) {
        $shell["environment"]["GNUSTEP_MAKEFILES"] = ([string]$makefiles).Trim()
      }
    }
  }

  return $shell
}

# themeInputs[].sourceSubdirectory: where in the checkout the theme builds,
# for a repository that holds several themes (funthemes builds Gumdrop from
# Themes/Gumdrop, which reaches ../../Shared). Relative to the checkout, and
# kept inside it. Returns $null when the value is fine, else what's wrong.
function Get-GpThemeSourceSubdirectoryProblem {
  param($Value)

  if (-not ($Value -is [string]) -or [string]::IsNullOrWhiteSpace($Value)) {
    return "must be a non-empty string when present."
  }
  $normalized = ($Value -replace '\\', '/').Trim()
  if ($normalized.StartsWith("/") -or $normalized -match '^[A-Za-z]:') {
    return "must be relative to the theme's source, not '$Value'."
  }
  $segments = @($normalized.Split('/') | Where-Object { $_ -ne "" -and $_ -ne "." })
  if ($segments.Count -eq 0) {
    return "must name a directory below the theme's source, not '$Value'."
  }
  if ($segments -contains "..") {
    return "must stay inside the theme's source; '..' isn't allowed in '$Value'."
  }
  return $null
}

# The directory a theme's build runs in: the checkout, or its
# sourceSubdirectory. Throws when the subdirectory isn't there.
function Resolve-GpThemeBuildPath {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Theme,
    [Parameter(Mandatory = $true)]
    [string]$SourcePath,
    [switch]$DryRun
  )

  if ([string]::IsNullOrWhiteSpace([string]$Theme.SourceSubdirectory)) {
    return $SourcePath
  }
  $buildPath = Join-Path $SourcePath ([string]$Theme.SourceSubdirectory)
  if (-not $DryRun -and -not (Test-Path -LiteralPath $buildPath -PathType Container)) {
    throw ("sourceSubdirectory '{0}' was not found in the theme's source {1}." -f $Theme.SourceSubdirectory, $SourcePath)
  }
  return $buildPath
}

function Get-GpThemeBuildCommand {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Theme,
    # The build shell's kind, for how the default install command quotes
    # GNUSTEP_HOME.
    [string]$ShellKind = "bash",
    # Where the theme installs, as the build shell writes the path.
    [Parameter(Mandatory = $true)]
    [string]$InstallHome
  )

  if (-not [string]::IsNullOrWhiteSpace([string]$Theme.BuildCommand)) {
    return [string]$Theme.BuildCommand
  }

  $installCommand = if (-not [string]::IsNullOrWhiteSpace([string]$Theme.InstallCommand)) {
    [string]$Theme.InstallCommand
  } else {
    # On the command line, since gnustep-make sets GNUSTEP_HOME = $(HOME) in
    # its own configuration and so ignores the environment's: the theme then
    # lands in the build user's real ~/GNUstep/Library/Themes. The path is
    # literal because GNUstep.sh unsets GNUSTEP_HOME, and a manifest's
    # bootstrapCommands may source it after the shell's environment is set.
    $quotedHome = if ($ShellKind -in @("pwsh", "powershell")) { Escape-GpPwshLiteral -Value $InstallHome } else { Escape-GpBashLiteral -Value $InstallHome }
    ("make install GNUSTEP_INSTALLATION_DOMAIN=USER GNUSTEP_HOME='{0}'" -f $quotedHome)
  }

  return ("make clean; make; {0}" -f $installCommand)
}

function Find-GpInstalledThemeBundle {
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Roots,
    [Parameter(Mandatory = $true)]
    [string]$ThemeName
  )

  $leaf = ("{0}.theme" -f $ThemeName)
  foreach ($root in @($Roots)) {
    if ([string]::IsNullOrWhiteSpace($root) -or -not (Test-Path $root)) {
      continue
    }

    foreach ($match in @(Get-ChildItem -Path $root -Directory -Recurse -Filter $leaf -ErrorAction SilentlyContinue | Select-Object -First 1)) {
      return [string]$match.FullName
    }
  }

  return $null
}

# Where a provisioned theme goes in the stage: runtime/lib/GNUstep/Themes, or,
# for an AppImage whose GNUstep.conf the backend writes
# (backends.appimage.gnustepConfig.systemRoot), that tree's Library/Themes,
# the system domain's theme folder the bundled runtime searches.
function Get-GpThemeStageRelativeRoot {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [string]$Backend
  )

  if ($Backend -eq "appimage") {
    $systemRoot = Get-GpAppImageSystemRoot -Manifest $Context.Manifest
    if (-not [string]::IsNullOrWhiteSpace($systemRoot)) {
      return ($systemRoot + "/Library/Themes")
    }
  }

  return "runtime/lib/GNUstep/Themes"
}

function Copy-GpThemeBundleToStage {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [string]$ThemeName,
    [Parameter(Mandatory = $true)]
    [string]$BundlePath,
    [string]$Backend
  )

  $stageRoot = Resolve-GpManifestPath -Context $Context -RelativePath $Context.Manifest["payload"]["stageRoot"]
  $themeRoot = Ensure-GpDirectory -Path (Join-Path $stageRoot (Get-GpThemeStageRelativeRoot -Context $Context -Backend $Backend))
  $destination = Join-Path $themeRoot ("{0}.theme" -f $ThemeName)
  if (Test-Path $destination) {
    Remove-Item -Recurse -Force $destination
  }
  Copy-Item -Recurse -Force $BundlePath $destination
  return $destination
}

function Convert-GpPathToRelative {
  param(
    [Parameter(Mandatory = $true)]
    [string]$BasePath,
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  $base = $BasePath.TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar) + [System.IO.Path]::DirectorySeparatorChar
  $baseUri = [System.Uri]::new($base)
  $pathUri = [System.Uri]::new($Path)
  return ([System.Uri]::UnescapeDataString($baseUri.MakeRelativeUri($pathUri).ToString()) -replace "/", [System.IO.Path]::DirectorySeparatorChar)
}

# The date for a file that goes into the package. SOURCE_DATE_EPOCH, when set,
# replaces the current time, so two builds of the same files can match.
function Get-GpPackagedReportTime {
  $epoch = [string]$env:SOURCE_DATE_EPOCH
  if ([string]::IsNullOrWhiteSpace($epoch)) {
    return (Get-Date).ToUniversalTime().ToString("o")
  }

  $seconds = [long]0
  if (-not [long]::TryParse($epoch, [System.Globalization.NumberStyles]::None, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$seconds) -or $seconds -gt 253402300799) {
    throw "SOURCE_DATE_EPOCH must be a whole number of seconds since 1970-01-01, not '$epoch'."
  }
  return [DateTimeOffset]::FromUnixTimeSeconds($seconds).UtcDateTime.ToString("o")
}

function Write-GpThemePayloadReport {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [object[]]$Themes,
    [string]$Backend
  )

  $stageRoot = Resolve-GpManifestPath -Context $Context -RelativePath $Context.Manifest["payload"]["stageRoot"]
  $metadataRootRelative = Split-Path -Parent (Get-GpThemePayloadReportRelativePath -Manifest $Context.Manifest)
  $metadataRoot = Ensure-GpDirectory -Path (Resolve-GpPathRelativeToBase -BasePath $stageRoot -Path $metadataRootRelative)
  $reportPath = Get-GpThemePayloadReportPath -Context $Context
  $items = @()

  foreach ($theme in @($Themes)) {
    $stagedPath = [string]$theme.StagedPath
    $structure = if (-not [string]::IsNullOrWhiteSpace($stagedPath) -and (Test-Path $stagedPath)) {
      Test-GpThemeBundleStructure -ThemePath $stagedPath -ThemeName ([string]$theme.Name) -Backend $Backend
    } else {
      $null
    }
    $items += [ordered]@{
      name = [string]$theme.Name
      source = [ordered]@{
        repo = $theme.Repo
        workspacePath = $theme.WorkspacePath
        sourceSubdirectory = $(if ($theme.PSObject.Properties["SourceSubdirectory"]) { $theme.SourceSubdirectory } else { $null })
        sourcePath = $theme.SourcePath
        ref = $theme.RequestedRef
        resolvedCommit = $theme.ResolvedCommit
      }
      required = [bool]$theme.Required
      default = [bool]$theme.Default
      backend = $Backend
      licenses = @(@($theme.Licenses) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | ForEach-Object { [string]$_ })
      stagedPath = $(if (-not [string]::IsNullOrWhiteSpace($stagedPath)) { Convert-GpPathToRelative -BasePath $stageRoot -Path $stagedPath } else { $null })
      executable = $(if ($null -ne $structure) { $structure.Executable } else { $null })
      info = $(if ($null -ne $structure) { $structure.InfoPath } else { $null })
      resources = $(if ($null -ne $structure) { @($structure.Resources) } else { @() })
      validationIssues = $(if ($null -ne $structure) { @($structure.Issues) } else { @() })
    }
  }

  $document = [ordered]@{
    formatVersion = 1
    generatedAt = Get-GpPackagedReportTime
    package = [ordered]@{
      id = [string]$Context.Manifest["package"]["id"]
      name = [string]$Context.Manifest["package"]["name"]
      version = [string]$Context.Manifest["package"]["version"]
    }
    themes = @($items)
  }

  $document | ConvertTo-Json -Depth 20 | Set-Content -Path $reportPath -Encoding utf8
  return $reportPath
}

function Get-GpThemeProvisioningCurrentResult {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [object[]]$Themes,
    [string]$Backend
  )

  $reportPath = Get-GpThemePayloadReportPath -Context $Context
  if (-not (Test-Path $reportPath)) {
    return $null
  }

  try {
    $report = Get-GpJsonFile -Path $reportPath
    $reportedThemes = @($report["themes"])
    $results = [System.Collections.Generic.List[psobject]]::new()
    foreach ($theme in @($Themes)) {
      $match = $null
      foreach ($reportedTheme in @($reportedThemes)) {
        if (-not ($reportedTheme -is [System.Collections.IDictionary])) {
          continue
        }
        if ([string]$reportedTheme["name"] -eq [string]$theme.Name -and [string]$reportedTheme["backend"] -eq [string]$Backend) {
          $match = $reportedTheme
          break
        }
      }

      if ($null -eq $match) {
        return $null
      }

      $source = if ($match.Contains("source") -and ($match["source"] -is [System.Collections.IDictionary])) {
        $match["source"]
      } else {
        @{}
      }
      $reportedRef = if ($source.Contains("ref")) { [string]$source["ref"] } else { $null }
      if ([string]$theme.Ref -ne $reportedRef) {
        return $null
      }
      if (-not [string]::IsNullOrWhiteSpace([string]$theme.Repo) -and [string]$theme.Repo -ne [string]$source["repo"]) {
        return $null
      }
      if (-not [string]::IsNullOrWhiteSpace([string]$theme.WorkspacePath) -and [string]$theme.WorkspacePath -ne [string]$source["workspacePath"]) {
        return $null
      }
      $reportedSubdirectory = if ($source.Contains("sourceSubdirectory")) { [string]$source["sourceSubdirectory"] } else { "" }
      if ([string]$theme.SourceSubdirectory -ne $reportedSubdirectory) {
        return $null
      }

      $stagedRelativePath = if ($match.Contains("stagedPath")) { [string]$match["stagedPath"] } else { $null }
      if ([string]::IsNullOrWhiteSpace($stagedRelativePath)) {
        return $null
      }

      $stageRoot = Resolve-GpManifestPath -Context $Context -RelativePath $Context.Manifest["payload"]["stageRoot"]
      $stagedPath = Resolve-GpPathRelativeToBase -BasePath $stageRoot -Path $stagedRelativePath
      if (-not (Test-Path $stagedPath -PathType Container)) {
        return $null
      }

      # A theme whose licence files are missing from the stage (or newly
      # listed) is provisioned again, so its notices can't point at nothing.
      $expectedLicenses = @(foreach ($license in @($theme.Licenses)) { Get-GpThemeLicenseStageRelativePath -Manifest $Context.Manifest -ThemeName ([string]$theme.Name) -FileName ([string]$license.FileName) })
      foreach ($expectedLicense in $expectedLicenses) {
        if (-not (Test-Path -LiteralPath (Resolve-GpPathRelativeToBase -BasePath $stageRoot -Path $expectedLicense) -PathType Leaf)) {
          return $null
        }
      }

      $results.Add([pscustomobject]@{
        Licenses = @($expectedLicenses)
        Name = $theme.Name
        Repo = $theme.Repo
        WorkspacePath = $theme.WorkspacePath
        SourceSubdirectory = $theme.SourceSubdirectory
        SourcePath = $(if ($source.Contains("sourcePath")) { [string]$source["sourcePath"] } else { $null })
        RequestedRef = $theme.Ref
        ResolvedCommit = $(if ($source.Contains("resolvedCommit")) { [string]$source["resolvedCommit"] } else { $null })
        Required = $theme.Required
        Default = $theme.Default
        StagedPath = $stagedPath
        DryRun = $false
        Reused = $true
      }) | Out-Null
    }

    return [pscustomobject]@{
      Themes = @($results.ToArray())
      ReportPath = $reportPath
    }
  } catch {
    return $null
  }
}

function Invoke-GpThemeProvisioning {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [string]$Backend,
    [string]$LogPath,
    [switch]$DryRun
  )

  if ([string]::IsNullOrWhiteSpace($LogPath)) {
    $LogPath = New-GpCommandLogPath -Context $Context -CommandName "provision-themes"
  }

  Ensure-GpDirectory -Path (Split-Path -Parent $LogPath) | Out-Null
  $outputPaths = Get-GpOutputPaths -Context $Context
  $sourceRoot = Ensure-GpDirectory -Path (Join-Path $outputPaths.TempRoot "theme-inputs/sources")
  $installBaseRoot = Ensure-GpDirectory -Path (Join-Path $outputPaths.TempRoot "theme-inputs/install")
  $lines = [System.Collections.Generic.List[string]]::new()
  $results = [System.Collections.Generic.List[psobject]]::new()
  $issues = [System.Collections.Generic.List[string]]::new()
  $themes = @(Get-GpThemeInputs -Manifest $Context.Manifest -Backend $Backend -ActiveOnly)

  $lines.Add(("[{0}] theme provisioning backend={1} dryRun={2}" -f (Get-Date).ToString("o"), $(if ([string]::IsNullOrWhiteSpace($Backend)) { "(host)" } else { $Backend }), [bool]$DryRun)) | Out-Null
  if ($themes.Count -eq 0) {
    $lines.Add("No active theme inputs apply.") | Out-Null
    Set-Content -Path $LogPath -Value $lines
    return [pscustomobject]@{
      Themes = @()
      LogPath = $LogPath
      ReportPath = $null
      DryRun = [bool]$DryRun
      Reused = $false
    }
  }

  if (-not $DryRun) {
    $current = Get-GpThemeProvisioningCurrentResult -Context $Context -Themes $themes -Backend $Backend
    if ($null -ne $current) {
      $lines.Add(("REUSE   theme payload report is current: {0}" -f $current.ReportPath)) | Out-Null
      Set-Content -Path $LogPath -Value $lines
      return [pscustomobject]@{
        Themes = @($current.Themes)
        LogPath = $LogPath
        ReportPath = $current.ReportPath
        DryRun = $false
        Reused = $true
      }
    }
  }

  foreach ($theme in @($themes)) {
    $lines.Add(("THEME   {0} required={1} default={2}" -f $theme.Name, $theme.Required, $theme.Default)) | Out-Null
    try {
      $sourcePath = Resolve-GpThemeSourcePath -Context $Context -Theme $theme -SourceRoot $sourceRoot -DryRun:$DryRun
      $buildPath = Resolve-GpThemeBuildPath -Theme $theme -SourcePath $sourcePath -DryRun:$DryRun
      $installRoot = Join-Path $installBaseRoot $theme.Name
      $resolvedCommit = if ($DryRun) { $null } else { Get-GpGitResolvedCommit -Path $sourcePath }
      $shellConfig = Get-GpThemeBuildShellConfig -Context $Context -Theme $theme -InstallRoot $installRoot -Backend $Backend
      $buildCommand = Get-GpThemeBuildCommand -Theme $theme -ShellKind ([string]$shellConfig["kind"]) -InstallHome ([string]$shellConfig["environment"]["GNUSTEP_HOME"])
      $lines.Add(("SOURCE  {0}" -f $sourcePath)) | Out-Null
      if (-not [string]::IsNullOrWhiteSpace([string]$theme.Repo)) { $lines.Add(("REPO    {0}" -f $theme.Repo)) | Out-Null }
      if (-not [string]::IsNullOrWhiteSpace([string]$theme.Ref)) { $lines.Add(("REF     {0}" -f $theme.Ref)) | Out-Null }
      if (-not [string]::IsNullOrWhiteSpace($resolvedCommit)) { $lines.Add(("COMMIT  {0}" -f $resolvedCommit)) | Out-Null }
      if ($buildPath -ne $sourcePath) { $lines.Add(("SUBDIR  {0}" -f $theme.SourceSubdirectory)) | Out-Null }
      $lines.Add(("BUILD   {0}" -f $buildCommand)) | Out-Null

      if ($DryRun) {
        $results.Add([pscustomobject]@{
          Name = $theme.Name
          Repo = $theme.Repo
          WorkspacePath = $theme.WorkspacePath
          SourceSubdirectory = $theme.SourceSubdirectory
          SourcePath = $sourcePath
          RequestedRef = $theme.Ref
          ResolvedCommit = $resolvedCommit
          Required = $theme.Required
          Default = $theme.Default
          StagedPath = $null
          DryRun = $true
        }) | Out-Null
        continue
      }

      Ensure-GpDirectory -Path $installRoot | Out-Null
      $invocation = Get-GpShellInvocation -ShellConfig $shellConfig -Command $buildCommand
      $themeLogPath = New-GpCommandLogPath -Context $Context -CommandName ("provision-theme-" + $theme.Name)
      Invoke-GpShellCommand -Invocation $invocation -WorkingDirectory $buildPath -LogPath $themeLogPath | Out-Null

      $bundlePath = Find-GpInstalledThemeBundle -Roots @($installRoot, $buildPath) -ThemeName $theme.Name
      if ([string]::IsNullOrWhiteSpace($bundlePath)) {
        throw ("Theme bundle {0}.theme was not found after build/install. Checked {1} and {2}." -f $theme.Name, $installRoot, $sourcePath)
      }

      $stagedPath = Copy-GpThemeBundleToStage -Context $Context -ThemeName $theme.Name -BundlePath $bundlePath -Backend $Backend
      $lines.Add(("STAGED  {0}" -f $stagedPath)) | Out-Null
      $stagedLicenses = @(Copy-GpThemeLicensesToStage -Context $Context -Theme $theme -SourcePath $sourcePath)
      foreach ($stagedLicense in $stagedLicenses) {
        $lines.Add(("LICENSE {0}" -f $stagedLicense)) | Out-Null
      }
      $results.Add([pscustomobject]@{
        Licenses = @($stagedLicenses)
        Name = $theme.Name
        Repo = $theme.Repo
        WorkspacePath = $theme.WorkspacePath
        SourceSubdirectory = $theme.SourceSubdirectory
        SourcePath = $sourcePath
        RequestedRef = $theme.Ref
        ResolvedCommit = $resolvedCommit
        Required = $theme.Required
        Default = $theme.Default
        StagedPath = $stagedPath
        DryRun = $false
      }) | Out-Null
    } catch {
      $message = ("{0}: {1}" -f $theme.Name, $_.Exception.Message)
      if ($theme.Required) {
        $lines.Add(("FAIL    {0}" -f $message)) | Out-Null
        $issues.Add($message) | Out-Null
      } else {
        $lines.Add(("WARN    {0}" -f $message)) | Out-Null
      }
    }
  }

  Set-Content -Path $LogPath -Value $lines
  if ($issues.Count -gt 0) {
    throw ("Theme provisioning failed: {0}. See log: {1}" -f ([string]::Join("; ", @($issues.ToArray()))), $LogPath)
  }

  $reportPath = $null
  if (-not $DryRun -and $results.Count -gt 0) {
    $reportPath = Write-GpThemePayloadReport -Context $Context -Themes @($results.ToArray()) -Backend $Backend
    Add-Content -Path $LogPath -Value ("REPORT  {0}" -f $reportPath)
  }

  return [pscustomobject]@{
    Themes = @($results.ToArray())
    LogPath = $LogPath
    ReportPath = $reportPath
    DryRun = [bool]$DryRun
    Reused = $false
  }
}

# The package version, for the build and stage commands to put into the app
# (its Info-gnustep.plist, an About panel): GP_PACKAGE_VERSION is always the
# effective version, and GP_PACKAGE_VERSION_OVERRIDE the override in effect
# (-PackageVersion, or the caller's GP_PACKAGE_VERSION_OVERRIDE), or unset
# without one. A stale GP_PACKAGE_VERSION in the caller's environment never
# reaches the commands.
function Get-GpPipelineCommandEnvironment {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context
  )

  $version = ""
  $package = $Context.Manifest["package"]
  if (($package -is [System.Collections.IDictionary]) -and $package.Contains("version")) {
    $version = [string]$package["version"]
  }

  return [ordered]@{
    GP_PACKAGE_VERSION = $version
    GP_PACKAGE_VERSION_OVERRIDE = [string]$Context.PackageVersionOverride
  }
}

function Invoke-GpPipelineCommand {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [Parameter(Mandatory = $true)]
    [ValidateSet("build", "stage")]
    [string]$StepName,
    [switch]$DryRun
  )

  $manifest = $Context.Manifest
  $pipeline = $manifest["pipeline"]
  $shellConfig = $pipeline["shell"]
  $step = $pipeline[$StepName]
  $workingDirectory = Resolve-GpManifestPath -Context $Context -RelativePath $pipeline["workingDirectory"]
  $logPath = New-GpCommandLogPath -Context $Context -CommandName $StepName
  $invocation = Get-GpShellInvocation -ShellConfig $shellConfig -Command ([string]$step["command"])
  $environment = Get-GpPipelineCommandEnvironment -Context $Context
  $result = Invoke-GpShellCommand -Invocation $invocation -WorkingDirectory $workingDirectory -LogPath $logPath -Environment $environment -DryRun:$DryRun

  return [pscustomobject]@{
    StepName = $StepName
    Command = [string]$step["command"]
    WorkingDirectory = $workingDirectory
    LogPath = $logPath
    DryRun = [bool]$DryRun
    ShellKind = $invocation.ShellKind
    OutputRoot = $(if ($step.Contains("outputRoot")) { Resolve-GpManifestPath -Context $Context -RelativePath ([string]$step["outputRoot"]) } else { $null })
    Result = $result
  }
}

# Returns the first syntax error in a script, or $null. The script is parsed
# and never run: -n makes the shell read commands without executing them, and
# the PowerShell parser only builds a syntax tree.
function Get-GpShellSyntaxError {
  param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("bash", "sh", "pwsh", "powershell")]
    [string]$ShellKind,
    [Parameter(Mandatory = $true)]
    [string]$Script
  )

  if ($ShellKind -in @("pwsh", "powershell")) {
    $tokens = $null
    $parseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseInput($Script, [ref]$tokens, [ref]$parseErrors) | Out-Null
    # These two depend on the modules and types on this machine, not on syntax.
    $syntaxErrors = @($parseErrors | Where-Object { $_.ErrorId -notin @("ModuleNotFoundDuringParse", "TypeNotFound") })
    if ($syntaxErrors.Count -gt 0) {
      return [string]$syntaxErrors[0].Message
    }
    return $null
  }

  # "shopt -s extglob" isn't executed under -n, so bash rejects a pattern it
  # would enable. Only a script that fails both ways has a syntax error.
  $optionSets = [System.Collections.Generic.List[string[]]]::new()
  if ($ShellKind -eq "bash") {
    $optionSets.Add([string[]]@("--noprofile", "--norc", "-n", "-c")) | Out-Null
    $optionSets.Add([string[]]@("--noprofile", "--norc", "-O", "extglob", "-n", "-c")) | Out-Null
  } else {
    $optionSets.Add([string[]]@("-n", "-c")) | Out-Null
  }

  $firstError = $null
  foreach ($options in $optionSets) {
    $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = Resolve-GpDefaultPosixShellProgram -Name $ShellKind
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardError = $true
    foreach ($argument in @($options) + @($Script)) {
      $startInfo.ArgumentList.Add([string]$argument) | Out-Null
    }
    # Startup files a shell may read before the script.
    foreach ($name in @("BASH_ENV", "ENV")) {
      $startInfo.Environment.Remove($name) | Out-Null
    }

    $process = [System.Diagnostics.Process]::Start($startInfo)
    $errorText = $process.StandardError.ReadToEnd()
    $process.WaitForExit()
    if ($process.ExitCode -eq 0) {
      return $null
    }
    if ($null -eq $firstError) {
      $firstError = [string]::Join(" ", @($errorText -split "\r?\n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }))
      if ([string]::IsNullOrWhiteSpace($firstError)) {
        $firstError = "the shell rejected it without a message"
      }
    }
  }

  return $firstError
}

# Checks the syntax of the build and stage commands, each joined with the
# bootstrap commands exactly as the pipeline runs it. Skipped says why nothing
# was checked.
function Test-GpPipelineCommandSyntax {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest
  )

  $issues = [System.Collections.Generic.List[string]]::new()
  $shellConfig = $Manifest["pipeline"]["shell"]
  $kind = [string]$shellConfig["kind"]

  # Another version or build of a shell can accept different syntax, so only
  # check with the shell that would run the commands.
  $skipped = $null
  if ($kind -notin @("bash", "sh", "pwsh", "powershell")) {
    $skipped = "pipeline.shell.kind '$kind' isn't supported by this check"
  } elseif ($kind -in @("bash", "sh")) {
    if ($shellConfig.Contains("program")) {
      $skipped = "pipeline.shell.program names its own shell, which this check doesn't run"
    } elseif ([System.IO.Path]::DirectorySeparatorChar -eq '\') {
      $skipped = "$kind commands are checked on Linux and macOS only"
    } elseif ($null -eq (Get-Command (Resolve-GpDefaultPosixShellProgram -Name $kind) -CommandType Application -ErrorAction SilentlyContinue)) {
      $skipped = "$kind isn't installed here"
    }
  } elseif ($kind -eq "pwsh" -and $PSVersionTable.PSVersion.Major -lt 7) {
    $skipped = "pwsh commands need PowerShell 7 to check"
  }

  if ($null -eq $skipped) {
    $bootstrapCommands = @()
    if ($shellConfig.Contains("bootstrapCommands")) {
      $bootstrapCommands = @($shellConfig["bootstrapCommands"])
    }

    foreach ($stepName in @("build", "stage")) {
      $command = [string]$Manifest["pipeline"][$stepName]["command"]
      $invocation = Get-GpShellInvocation -ShellConfig $shellConfig -Command $command
      $syntaxError = Get-GpShellSyntaxError -ShellKind $kind -Script ([string]@($invocation.ArgumentList)[-1])
      if ($null -eq $syntaxError) {
        continue
      }

      # Name the first entry that also fails alone. A construct can span
      # entries, so an entry failing alone is not an error by itself.
      $label = "pipeline.$stepName.command with pipeline.shell.bootstrapCommands"
      $pieces = [System.Collections.Generic.List[psobject]]::new()
      for ($index = 0; $index -lt $bootstrapCommands.Count; $index++) {
        $pieces.Add([pscustomobject]@{ Label = "pipeline.shell.bootstrapCommands[$index]"; Text = [string]$bootstrapCommands[$index] }) | Out-Null
      }
      $pieces.Add([pscustomobject]@{ Label = "pipeline.$stepName.command"; Text = $command }) | Out-Null
      foreach ($piece in $pieces) {
        if ([string]::IsNullOrWhiteSpace($piece.Text)) {
          continue
        }
        $pieceError = Get-GpShellSyntaxError -ShellKind $kind -Script $piece.Text
        if ($null -ne $pieceError) {
          $label = $piece.Label
          $syntaxError = $pieceError
          break
        }
      }

      $message = "$label has a $kind syntax error: $syntaxError"
      if (-not $issues.Contains($message)) {
        $issues.Add($message) | Out-Null
      }
    }
  }

  return [pscustomobject]@{
    Issues  = [string[]]@($issues.ToArray())
    Skipped = $skipped
  }
}

# Checks launch.pathPrepend against a staged folder, if there is one. Before
# the first stage there's nothing to compare with, so nothing is reported.
function Test-GpStagedSearchPaths {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context
  )

  $issues = [System.Collections.Generic.List[string]]::new()
  $stageRoot = Resolve-GpManifestPath -Context $Context -RelativePath ([string]$Context.Manifest["payload"]["stageRoot"])
  $staged = (Test-Path -LiteralPath $stageRoot -PathType Container) -and
    (@(Get-ChildItem -LiteralPath $stageRoot -Force | Select-Object -First 1).Count -gt 0)

  if ($staged) {
    foreach ($item in @($Context.Manifest["launch"]["pathPrepend"])) {
      $path = [string]$item
      # A backend expands {@...} tokens itself.
      if ([string]::IsNullOrWhiteSpace($path) -or $path.Contains("{@")) {
        continue
      }
      if (-not (Test-Path -LiteralPath (Resolve-GpPathRelativeToBase -BasePath $stageRoot -Path $path) -PathType Container)) {
        $issues.Add("launch.pathPrepend lists '$path', but the staged folder has no such folder: $stageRoot. If that stage is old, stage again. If the app doesn't need the folder, set launch.pathPrepend without it: leaving the setting out keeps the profile's list, and [] clears it.") | Out-Null
      }
    }
  }

  return [pscustomobject]@{
    Issues    = [string[]]@($issues.ToArray())
    StageRoot = $stageRoot
    Checked   = [bool]$staged
  }
}

function Resolve-GpBackendName {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest,
    [string]$RequestedBackend
  )

  if (-not [string]::IsNullOrWhiteSpace($RequestedBackend)) {
    $backendName = $RequestedBackend.Trim()
    if (-not (Test-GpBackendEnabled -Manifest $Manifest -Backend $backendName)) {
      $enabledBackends = @(Get-GpEnabledBackends -Manifest $Manifest)
      $enabledText = if ($enabledBackends.Count -gt 0) { [string]::Join(", ", $enabledBackends) } else { "(none)" }
      throw "Requested backend '$backendName' is not enabled in the manifest. Enabled backends: $enabledText"
    }
    return $backendName
  }

  $enabledBackends = @(Get-GpEnabledBackends -Manifest $Manifest)
  if ($enabledBackends.Count -eq 1) {
    return $enabledBackends[0]
  }

  if ($enabledBackends.Count -eq 0) {
    throw "No enabled backends found in manifest."
  }

  throw "Multiple enabled backends found. Specify -Backend explicitly."
}

function Invoke-GpSharedValidation {
  param(
    [Parameter(Mandatory = $true)]
    [psobject]$Context,
    [switch]$DryRun
  )

  $plan = Get-GpValidationPlan -Context $Context
  $outputPaths = Get-GpOutputPaths -Context $Context
  Ensure-GpDirectory -Path $outputPaths.ValidationRoot | Out-Null
  $logPath = New-GpCommandLogPath -Context $Context -CommandName "validate"

  if ($DryRun) {
    Set-Content -Path $logPath -Value "Shared validation dry-run"
    return [pscustomobject]@{
      Mode = "dry-run"
      LogPath = $logPath
      Plan = $plan
    }
  }

  $missing = [System.Collections.Generic.List[string]]::new()
  $lines = [System.Collections.Generic.List[string]]::new()
  $lines.Add(("Validation kind: {0}" -f $plan.Kind)) | Out-Null

  foreach ($item in $plan.RequiredPaths) {
    if ($item.PSObject.Properties["IsPattern"] -and [bool]$item.IsPattern) {
      $matches = @(Resolve-GpValidationPathMatches -ResolvedPath $item.Path)
      if ($matches.Count -gt 0) {
        $lines.Add(("OK      {0} -> {1}" -f $item.Label, $item.Pattern)) | Out-Null
        foreach ($match in $matches) {
          $lines.Add(("MATCH   {0}" -f $match)) | Out-Null
        }
      } else {
        $message = ("MISSING {0} -> {1}" -f $item.Label, $item.Pattern)
        $lines.Add($message) | Out-Null
        $missing.Add($message) | Out-Null
      }
    } elseif (Test-Path $item.Path) {
      $lines.Add(("OK      {0} -> {1}" -f $item.Label, $item.Path)) | Out-Null
    } else {
      $message = ("MISSING {0} -> {1}" -f $item.Label, $item.Path)
      $lines.Add($message) | Out-Null
      $missing.Add($message) | Out-Null
    }
  }

  $stageContract = Invoke-GpPackageContractAssertions -Context $Context -Scope "stage"
  foreach ($issue in @($stageContract.Issues)) {
    $missing.Add($issue) | Out-Null
  }
  $stageRoot = Resolve-GpManifestPath -Context $Context -RelativePath $Context.Manifest["payload"]["stageRoot"]
  $toolchainPin = if (Test-Path -LiteralPath $stageRoot) { Test-GpToolchainPin -Context $Context -PayloadRoot $stageRoot } else { [pscustomobject]@{ Lines = @(); Issues = @() } }
  foreach ($issue in @($toolchainPin.Issues)) {
    $missing.Add($issue) | Out-Null
  }

  if ($lines.Count -gt 0) {
    Set-Content -Path $logPath -Value $lines
    if (@($stageContract.Lines).Count -gt 0) {
      Add-Content -Path $logPath -Value ""
      Add-Content -Path $logPath -Value "[stage contract]"
      Add-Content -Path $logPath -Value @($stageContract.Lines)
    }
  } else {
    Set-Content -Path $logPath -Value @($stageContract.Lines)
  }
  if (@($toolchainPin.Lines).Count -gt 0) {
    Add-Content -Path $logPath -Value ""
    Add-Content -Path $logPath -Value "[toolchain]"
    Add-Content -Path $logPath -Value @($toolchainPin.Lines)
  }

  if ($missing.Count -gt 0) {
    throw "Shared validation failed. See log: $logPath"
  }

  return [pscustomobject]@{
    Mode = "execute"
    LogPath = $logPath
    Plan = $plan
  }
}

function Get-GpManifestSummary {
  param(
    [Parameter(Mandatory = $true)]
    [System.Collections.IDictionary]$Manifest
  )

  $package = $Manifest["package"]
  $pipeline = $Manifest["pipeline"]
  $payload = $Manifest["payload"]
  $launch = $Manifest["launch"]
  $outputs = $Manifest["outputs"]
  $validation = $Manifest["validation"]
  $updates = if ($Manifest.Contains("updates") -and ($Manifest["updates"] -is [System.Collections.IDictionary])) {
    $Manifest["updates"]
  } else {
    @{}
  }

  return [pscustomobject]@{
    PackageId       = $package["id"]
    Name            = $package["name"]
    Version         = $package["version"]
    Manufacturer    = $package["manufacturer"]
    Profiles        = [string[]]@(Get-GpRequestedProfiles -Manifest $Manifest)
    StageRoot       = $payload["stageRoot"]
    EntryRelative   = $launch["entryRelativePath"]
    BuildCommand    = $pipeline["build"]["command"]
    StageCommand    = $pipeline["stage"]["command"]
    ShellKind       = $pipeline["shell"]["kind"]
    LogRoot         = $outputs["logRoot"]
    PackageRoot     = $outputs["packageRoot"]
    ValidationKind  = $validation["smoke"]["kind"]
    UpdatesEnabled  = [bool]($updates.Contains("enabled") -and $updates["enabled"])
    UpdateChannel   = $(if ($updates.Contains("channel")) { [string]$updates["channel"] } else { $null })
    ComplianceNoticeCount = @(Get-GpComplianceEntries -Manifest $Manifest).Count
    EnabledBackends = [string[]]@(Get-GpEnabledBackends -Manifest $Manifest)
  }
}
