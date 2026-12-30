[CmdletBinding()]
param(
  [ValidateSet("manifest-check", "resolve-manifest", "describe", "launch-plan", "backend-list", "host-preflight", "build", "stage", "provision", "package", "validate")]
  [string]$Command = "describe",
  [string]$Manifest = "examples/sample-gui/package.manifest.json",
  [string]$Backend,
  [ValidateSet("", "windows", "linux", "macos")]
  [string]$Platform,
  [string]$PackageVersion,
  [switch]$InstallHostDependencies,
  [switch]$DryRun,
  [switch]$RunSmoke
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "lib/core.ps1")

$context = Get-GpManifestContext -Path $Manifest -PackageVersion $PackageVersion -Backend $Backend -Platform $Platform
$manifestData = $context.Manifest
$issues = @()
$issues += @(Test-GpManifestSchema -Path $context.ManifestPath)
$issues += @(Test-GpManifest -Manifest $manifestData)

# Only for manifest-check: the other commands may run on a machine without the
# manifest's shell, or before the app is staged again.
$syntaxCheck = $null
$searchPathCheck = $null
if ($Command -eq "manifest-check" -and $issues.Count -eq 0) {
  $syntaxCheck = Test-GpPipelineCommandSyntax -Manifest $manifestData
  $searchPathCheck = Test-GpStagedSearchPaths -Context $context
  $issues += @($syntaxCheck.Issues)
  $issues += @($searchPathCheck.Issues)
}

if ($issues.Count -gt 0) {
  Write-Host "Manifest validation failed: $($context.ManifestPath)"
  foreach ($issue in $issues) {
    Write-Host "  - $issue"
  }
  # Thrown, not "exit 1": run-packaging-pipeline.ps1 runs this script inside its
  # own process, where exit ends only this script and the pipeline goes on.
  throw "Manifest validation failed with $($issues.Count) issue(s): $($context.ManifestPath)"
}

$summary = Get-GpManifestSummary -Manifest $manifestData
$enabledBackends = @($summary.EnabledBackends)
$enabledBackendText = if ($enabledBackends.Count -gt 0) { [string]::Join(', ', $enabledBackends) } else { "(none)" }

switch ($Command) {
  "manifest-check" {
    Write-Host "Manifest is valid: $($context.ManifestPath)"
    Write-Host "Package: $($summary.Name) $($summary.Version)"
    Write-Host "Target platform: $($context.TargetPlatform)$(if ($context.PlatformOverrideApplied) { ' (platformOverrides applied)' })"
    if ($summary.Profiles.Count -gt 0) {
      Write-Host "Profiles: $([string]::Join(', ', $summary.Profiles))"
    }
    Write-Host "Compliance notices: $($summary.ComplianceNoticeCount)"
    Write-Host "Enabled backends: $enabledBackendText"
    if ($null -ne $syntaxCheck.Skipped) {
      Write-Host "Build and stage command syntax: not checked ($($syntaxCheck.Skipped))"
    } else {
      Write-Host "Build and stage command syntax: ok (nothing was run)"
    }
    if ($searchPathCheck.Checked) {
      Write-Host "Search paths: found in $($searchPathCheck.StageRoot)"
    } else {
      Write-Host "Search paths: not checked (nothing staged yet)"
    }
    break
  }

  "resolve-manifest" {
    $manifestData | ConvertTo-Json -Depth 20
    break
  }

  "backend-list" {
    foreach ($backendName in $enabledBackends) {
      Write-Output $backendName
    }
    break
  }

  "launch-plan" {
    Get-GpLaunchContract -Context $context | ConvertTo-Json -Depth 20
    break
  }

  "describe" {
    Write-Host "Manifest: $($context.ManifestPath)"
    Write-Host "Package ID: $($summary.PackageId)"
    Write-Host "Name: $($summary.Name)"
    Write-Host "Version: $($summary.Version)"
    if (-not [string]::IsNullOrWhiteSpace($context.PackageVersionOverride)) {
      Write-Host "Version override: $($context.PackageVersionOverride)"
    }
    Write-Host "Manufacturer: $($summary.Manufacturer)"
    Write-Host "Target platform: $($context.TargetPlatform)$(if ($context.PlatformOverrideApplied) { ' (platformOverrides applied)' })"
    Write-Host "Shell kind: $($summary.ShellKind)"
    if ($summary.Profiles.Count -gt 0) {
      Write-Host "Profiles: $([string]::Join(', ', $summary.Profiles))"
    }
    Write-Host "Compliance notices: $($summary.ComplianceNoticeCount)"
    Write-Host "Stage root: $($summary.StageRoot)"
    Write-Host "Entry path: $($summary.EntryRelative)"
    Write-Host "Build command: $($summary.BuildCommand)"
    Write-Host "Stage command: $($summary.StageCommand)"
    Write-Host "Package root: $($summary.PackageRoot)"
    Write-Host "Log root: $($summary.LogRoot)"
    Write-Host "Validation kind: $($summary.ValidationKind)"
    $hostDependencies = Get-GpHostDependencies -Context $context
    Write-Host "Host dependencies (windows/msys2): $(@($hostDependencies.WindowsMsys2Packages).Count)"
    Write-Host "Host dependencies (linux/apt): $(@($hostDependencies.LinuxAptPackages).Count)"
    Write-Host "Theme inputs: $(@(Get-GpThemeInputs -Manifest $manifestData).Count)"
    if ($summary.UpdatesEnabled) {
      Write-Host "Updates: enabled ($($summary.UpdateChannel))"
    } else {
      Write-Host "Updates: disabled"
    }
    Write-Host "Enabled backends: $enabledBackendText"
    break
  }

  "host-preflight" {
    $result = Invoke-GpHostDependencyPreflight -Context $context -Backend $Backend -InstallMissing:$InstallHostDependencies -DryRun:$DryRun
    if ($DryRun) {
      $result | ConvertTo-Json -Depth 20
    } else {
      Write-Host "Host dependency preflight completed. Log: $($result.LogPath)"
    }
    break
  }

  "build" {
    $result = Invoke-GpPipelineCommand -Context $context -StepName "build" -DryRun:$DryRun
    if ($DryRun) {
      $result | ConvertTo-Json -Depth 10
    } else {
      Write-Host "Build completed. Log: $($result.LogPath)"
    }
    break
  }

  "stage" {
    $result = Invoke-GpPipelineCommand -Context $context -StepName "stage" -DryRun:$DryRun
    if ($DryRun) {
      $result | ConvertTo-Json -Depth 10
    } else {
      Write-Host "Stage completed. Output root: $($result.OutputRoot)"
      Write-Host "Log: $($result.LogPath)"
    }
    break
  }

  "provision" {
    $backendName = if (-not [string]::IsNullOrWhiteSpace($Backend)) {
      Resolve-GpBackendName -Manifest $manifestData -RequestedBackend $Backend
    } else {
      $null
    }
    $result = Invoke-GpThemeProvisioning -Context $context -Backend $backendName -DryRun:$DryRun
    if ($DryRun) {
      $result | ConvertTo-Json -Depth 20
    } else {
      Write-Host "Theme provisioning completed. Log: $($result.LogPath)"
    }
    break
  }

  "package" {
    $backendName = Resolve-GpBackendName -Manifest $manifestData -RequestedBackend $Backend
    Invoke-GpThemeProvisioning -Context $context -Backend $backendName -DryRun:$DryRun | Out-Null
    $backendScript = Join-Path $context.ToolRoot ("backends\\{0}\\package.ps1" -f $backendName)
    if (-not (Test-Path $backendScript)) {
      throw "Backend package script not found: $backendScript"
    }

    $backendLogPath = New-GpCommandLogPath -Context $context -CommandName ("package-" + $backendName)
    & $backendScript -Manifest $context.ManifestPath -PackageVersion $context.PackageVersionOverride -Platform $context.TargetPlatform -DryRun:$DryRun -LogPath $backendLogPath
    if (-not $DryRun) {
      Write-Host "Backend package command completed. Log: $backendLogPath"
    }
    break
  }

  "validate" {
    if (-not [string]::IsNullOrWhiteSpace($Backend)) {
      $backendName = Resolve-GpBackendName -Manifest $manifestData -RequestedBackend $Backend
      $backendScript = Join-Path $context.ToolRoot ("backends\\{0}\\validate.ps1" -f $backendName)
      if (-not (Test-Path $backendScript)) {
        throw "Backend validation script not found: $backendScript"
      }

      $backendLogPath = New-GpCommandLogPath -Context $context -CommandName ("validate-" + $backendName)
      & $backendScript -Manifest $context.ManifestPath -PackageVersion $context.PackageVersionOverride -Platform $context.TargetPlatform -DryRun:$DryRun -RunSmoke:$RunSmoke -LogPath $backendLogPath
      if (-not $DryRun) {
        Write-Host "Backend validation completed. Log: $backendLogPath"
      }
    } else {
      $themeInputs = @(Get-GpThemeInputs -Manifest $manifestData)
      if ($themeInputs.Count -gt 0) {
        Write-Host "Shared validation checks the current staged layout only. Use -Backend for backend-aware theme validation or run provision/package with the target backend first."
      }
      $result = Invoke-GpSharedValidation -Context $context -DryRun:$DryRun
      if ($DryRun) {
        $result | ConvertTo-Json -Depth 20
      } else {
        Write-Host "Shared validation passed. Log: $($result.LogPath)"
      }
    }
    break
  }
}
