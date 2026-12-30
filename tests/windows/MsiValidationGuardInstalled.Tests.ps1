Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# This test really installs an MSI, so it runs only on a GitHub-hosted runner, a machine that is
# thrown away afterwards. Everywhere else, self-hosted runners included, it is skipped.
BeforeDiscovery {
  $onDisposableRunner = $IsWindows -and $env:GITHUB_ACTIONS -eq "true" -and $env:RUNNER_ENVIRONMENT -eq "github-hosted"
}

Describe "MSI validation where an older version is installed" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\.."))
    . (Join-Path $script:repoRoot "scripts\lib\core.ps1")
    . (Join-Path $script:repoRoot "backends\msi\lib\msi.ps1")

    # What Windows Installer itself says, through its COM object: not the packager's own lookup,
    # which is part of what's being tested.
    function Get-GpInstallerValue {
      param([string]$Property, [string[]]$Arguments)
      $installer = New-Object -ComObject WindowsInstaller.Installer
      return $installer.GetType().InvokeMember($Property, [System.Reflection.BindingFlags]::GetProperty, $null, $installer, [object[]]$Arguments)
    }

    function Get-GpInstalledFacts {
      param([string]$UpgradeCode, [string]$ProductCode, [string]$Folder)
      $hashes = [ordered]@{}
      foreach ($file in @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force | Sort-Object FullName)) {
        $hashes[[System.IO.Path]::GetRelativePath($Folder, $file.FullName)] = (Get-FileHash -Algorithm SHA256 -LiteralPath $file.FullName).Hash
      }
      return [pscustomobject]@{
        Related = [string[]]@(foreach ($code in (Get-GpInstallerValue "RelatedProducts" @($UpgradeCode))) { [string]$code })
        State = [int](Get-GpInstallerValue "ProductState" @($ProductCode))
        Version = [string](Get-GpInstallerValue "ProductInfo" @($ProductCode, "VersionString"))
        FileCount = $hashes.Count
        Files = ($hashes | ConvertTo-Json)
      }
    }

    function Invoke-GpTestMsiExec {
      param([string]$Action, [string]$Target, [string]$Log)
      # Checked again here, next to the only calls that change the machine.
      if ($env:GITHUB_ACTIONS -ne "true" -or $env:RUNNER_ENVIRONMENT -ne "github-hosted") {
        throw "This test only installs on a GitHub-hosted runner."
      }
      $process = Start-Process msiexec.exe -Wait -PassThru -ArgumentList @($Action, "`"$Target`"", "/qn", "/norestart", "/l*v", "`"$Log`"")
      if ($process.ExitCode -ne 0) {
        if (Test-Path -LiteralPath $Log) { Get-Content -LiteralPath $Log -Tail 60 | Write-Host }
        throw "msiexec $Action failed with exit code $($process.ExitCode)."
      }
    }

    # Packages the staged sample as this version, with a file that differs between versions.
    function New-GpSampleMsi {
      param([string]$Version)
      Set-Content -LiteralPath (Join-Path $script:sample "dist\stage\app\SampleGNUstepApp.app\Resources\guard-version.txt") -Value $Version
      & $script:pipeline -Manifest $script:manifestPath -Backend msi -PackageVersion $Version -SkipHostPreflight -SkipBuild -SkipStage -SkipProvision -SkipSharedValidation -SkipBackendValidation | Out-Host
      $context = Get-GpManifestContext -Path $script:manifestPath -PackageVersion $Version -Backend "msi"
      return (Get-GpMsiConfig -Context $context).ArtifactPlan.ArtifactPath
    }
  }

  # Without this, a change in how GitHub names its runners would skip the real test unnoticed.
  It "knows whether this machine is a GitHub-hosted runner" -Skip:($env:GITHUB_ACTIONS -ne "true") {
    $env:RUNNER_ENVIRONMENT | Should -BeIn @("github-hosted", "self-hosted")
  }

  It "refuses before installing, and leaves the installed version as it was" -Skip:(-not $onDisposableRunner) {
    $id = [guid]::NewGuid().ToString("N").Substring(0, 8)
    $upgradeCode = [guid]::NewGuid().ToString("B").ToUpperInvariant()
    $root = Join-Path $env:RUNNER_TEMP "gpguard-$id"
    $script:sample = Join-Path $root "sample"
    $script:manifestPath = Join-Path $script:sample "package.manifest.json"
    $script:pipeline = Join-Path $script:repoRoot "scripts\run-packaging-pipeline.ps1"
    $folder = Join-Path $env:LOCALAPPDATA "GpGuard$id"
    $oldCode = $null
    $oldVersion = $null
    $installedHere = $false
    $failure = $null

    try {
      # A copy of the sample app under names and an upgrade code of its own. It is never started.
      New-Item -ItemType Directory -Path $script:sample | Out-Null
      foreach ($name in @("scripts", "src", "package.manifest.json")) {
        Copy-Item -Recurse -LiteralPath (Join-Path $script:repoRoot "examples\sample-gui\$name") -Destination $script:sample
      }
      $manifest = Get-Content -Raw -LiteralPath $script:manifestPath | ConvertFrom-Json -AsHashtable
      $manifest["package"]["name"] = "GpGuard$id"
      $manifest["integrations"]["shortcutName"] = "GpGuard $id"
      $manifest["integrations"].Remove("fileAssociations")
      $manifest["validation"]["smoke"]["enabled"] = $false
      $msi = $manifest["backends"]["msi"]
      $msi["upgradeCode"] = $upgradeCode.Trim("{", "}")
      $msi["productName"] = "GpGuard $id"
      $msi["shortcutName"] = "GpGuard $id"
      $msi["installDirectoryName"] = "GpGuard$id"
      $manifest | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $script:manifestPath
      & $script:pipeline -Manifest $script:manifestPath -Backend msi -SkipHostPreflight -SkipProvision -SkipSharedValidation -SkipPackage -SkipBackendValidation | Out-Host

      $oldMsi = Join-Path $root "old.msi"
      Move-Item -LiteralPath (New-GpSampleMsi -Version "1.0.0") -Destination $oldMsi
      $newMsi = New-GpSampleMsi -Version "1.1.0"
      $oldCode = Get-GpMsiPackageProperty -Path $oldMsi -Name "ProductCode"
      $newCode = Get-GpMsiPackageProperty -Path $newMsi -Name "ProductCode"
      $oldVersion = Get-GpMsiPackageProperty -Path $oldMsi -Name "ProductVersion"
      $newCode | Should -Not -Be $oldCode
      Get-GpMsiPackageProperty -Path $newMsi -Name "ProductVersion" | Should -Not -Be $oldVersion
      foreach ($path in @($oldMsi, $newMsi)) { Get-GpMsiPackageProperty -Path $path -Name "UpgradeCode" | Should -Be $upgradeCode }

      # Nothing of this fixture is here yet, so whatever appears next was installed by this test.
      Get-GpInstallerValue "ProductState" @($oldCode) | Should -Be -1
      Test-Path -LiteralPath $folder | Should -BeFalse
      Invoke-GpTestMsiExec -Action "/i" -Target $oldMsi -Log (Join-Path $root "old-install.log")
      $installedHere = $true

      $before = Get-GpInstalledFacts -UpgradeCode $upgradeCode -ProductCode $oldCode -Folder $folder
      $before.State | Should -Be 5
      $before.Related | Should -Be @($oldCode)
      $before.Version | Should -Be $oldVersion
      $before.FileCount | Should -BeGreaterThan 0
      Get-Content -LiteralPath (Join-Path $folder "app\SampleGNUstepApp.app\Resources\guard-version.txt") | Should -Be "1.0.0"

      # The step a packaging run ends with, on the newer package.
      $message = $null
      try {
        & $script:pipeline -Manifest $script:manifestPath -Backend msi -PackageVersion "1.1.0" -SkipHostPreflight -SkipBuild -SkipStage -SkipProvision -SkipSharedValidation -SkipPackage | Out-Host
      } catch {
        $message = $_.Exception.Message
      }

      $message | Should -Not -BeNullOrEmpty -Because "validation must refuse"
      $message | Should -BeLike "MSI validation stopped: GpGuard $id is already installed or advertised here ($oldCode).*-SkipBackendValidation*"

      # It stopped before msiexec: the log says what it checked, and there's no install log.
      $logFolder = Join-Path $script:sample "dist\logs\validate-msi"
      $logs = @(Get-ChildItem -LiteralPath $logFolder -File)
      $logs.Count | Should -Be 1 -Because "only the validation's own log should be there: $($logs.Name -join ', ')"
      $log = Get-Content -Raw -LiteralPath $logs[0].FullName
      $log.Contains("Validation artifact: $newMsi") | Should -BeTrue
      $log.Contains("Installing MSI") | Should -BeFalse
      Get-GpInstallerValue "ProductState" @($newCode) | Should -Be -1

      $after = Get-GpInstalledFacts -UpgradeCode $upgradeCode -ProductCode $oldCode -Folder $folder
      $after.State | Should -Be 5
      $after.Related | Should -Be @($oldCode)
      $after.Version | Should -Be $before.Version
      $after.Files | Should -Be $before.Files
    } catch {
      $failure = $_
    }

    # Removes only the product this test installed, by its product code. If validation replaced it
    # after all, the replacement stays, and the test has already failed.
    try {
      if ($installedHere) {
        $state = [int](Get-GpInstallerValue "ProductState" @($oldCode))
        if ($state -ne 5) { throw "The installed fixture is now in state $state, so nothing was removed." }
        Invoke-GpTestMsiExec -Action "/x" -Target $oldCode -Log (Join-Path $root "old-uninstall.log")
        Get-GpInstallerValue "ProductState" @($oldCode) | Should -Be -1
      }
    } catch {
      # The first failure is the one to report.
      if ($null -eq $failure) { throw }
      Write-Warning "Clean-up: $($_.Exception.Message)"
    }
    if ($null -ne $failure) { throw $failure }
  }
}
