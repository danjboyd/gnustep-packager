Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Installs an MSI and updates it with the real gp-update-helper, so it runs only on a GitHub-hosted
# runner, a machine that is thrown away afterwards. Everywhere else it is skipped.
BeforeDiscovery {
  $onDisposableRunner = $IsWindows -and $env:GITHUB_ACTIONS -eq "true" -and $env:RUNNER_ENVIRONMENT -eq "github-hosted"
}

Describe "Updating an installed MSI" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\.."))
    . (Join-Path $script:repoRoot "scripts\lib\core.ps1")
    . (Join-Path $script:repoRoot "backends\msi\lib\msi.ps1")

    function Get-GpProductState {
      param([string]$ProductCode)
      $installer = New-Object -ComObject WindowsInstaller.Installer
      return [int]$installer.GetType().InvokeMember("ProductState", [System.Reflection.BindingFlags]::GetProperty, $null, $installer, [object[]]@($ProductCode))
    }

    function Invoke-GpTestMsiExec {
      param([string]$Action, [string]$Target, [string]$Log)
      # Checked again here, next to the calls that change the machine.
      if ($env:GITHUB_ACTIONS -ne "true" -or $env:RUNNER_ENVIRONMENT -ne "github-hosted") {
        throw "This test only installs on a GitHub-hosted runner."
      }
      $process = Start-Process msiexec.exe -Wait -PassThru -ArgumentList @($Action, "`"$Target`"", "/qn", "/norestart", "/l*v", "`"$Log`"")
      if ($process.ExitCode -ne 0) { throw "msiexec $Action failed with exit code $($process.ExitCode)." }
    }

    # Packages the staged sample as this version, with a file that differs between versions.
    function New-GpSampleMsi {
      param([string]$Version, [string]$Destination)
      Set-Content -LiteralPath (Join-Path $script:sample "dist\stage\app\SampleGNUstepApp.app\Resources\update-version.txt") -Value $Version
      & $script:pipeline -Manifest $script:manifestPath -Backend msi -PackageVersion $Version -SkipHostPreflight -SkipBuild -SkipStage -SkipProvision -SkipSharedValidation -SkipBackendValidation | Out-Host
      $context = Get-GpManifestContext -Path $script:manifestPath -PackageVersion $Version -Backend "msi"
      Move-Item -LiteralPath (Get-GpMsiConfig -Context $context).ArtifactPlan.ArtifactPath -Destination $Destination
    }

    # Signs with the published test key (docs/update-feed-contract.md, "Test vector"), which
    # manifest validation refuses for apps.
    function Get-GpTestSignature {
      param([string]$Path)
      $seed = [System.Text.Encoding]::ASCII.GetBytes("gnustep-packager test key, never")
      $der = [byte[]]([System.Convert]::FromHexString("302e020100300506032b657004220420") + $seed)
      $key = Join-Path $script:root "test-key.pem"
      $signature = Join-Path $script:root "signature.bin"
      [System.IO.File]::WriteAllText($key, "-----BEGIN PRIVATE KEY-----`n$([System.Convert]::ToBase64String($der))`n-----END PRIVATE KEY-----`n")
      & openssl pkeyutl -sign -inkey $key -rawin -in $Path -out $signature | Out-Host
      if ($LASTEXITCODE -ne 0) { throw "openssl could not sign (exit $LASTEXITCODE)." }
      return [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($signature))
    }

    # Starts one window of the app, which prepares the update.
    function Start-GpTestWindow {
      $start = [System.Diagnostics.ProcessStartInfo]::new($env:GP_UPDATE_OWNER_PROBE_PATH)
      foreach ($argument in @("update", $script:updates, $env:GP_UPDATE_HELPER_PATH, $script:template)) { $start.ArgumentList.Add($argument) }
      $start.RedirectStandardInput = $true
      $start.RedirectStandardOutput = $true
      $start.UseShellExecute = $false
      $window = [System.Diagnostics.Process]::Start($start)
      $line = $window.StandardOutput.ReadLine()
      if ($line -ne "ready") {
        $window.WaitForExit()
        $state = Join-Path $script:updates "update-state.json"
        if (Test-Path -LiteralPath $state) { Get-Content -Raw -LiteralPath $state | Out-Host }
        throw "The update was not prepared (exit $($window.ExitCode))."
      }
      return $window
    }

    function Wait-GpTestRestart {
      param([string]$Marker)
      $deadline = [datetime]::UtcNow.AddMinutes(3)
      while (-not (Test-Path -LiteralPath $Marker) -and [datetime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 500 }
      if (-not (Test-Path -LiteralPath $Marker)) {
        foreach ($name in @("update-state.json", "msiexec.log")) {
          $file = Join-Path $script:updates $name
          if (Test-Path -LiteralPath $file) { Get-Content -LiteralPath $file -Tail 60 | Out-Host }
        }
      }
      Test-Path -LiteralPath $Marker | Should -BeTrue -Because "the app should be started again"
    }
  }

  It "has the updater's test programs" -Skip:(-not $onDisposableRunner) {
    $env:GP_UPDATE_HELPER_PATH | Should -Exist
    $env:GP_UPDATE_OWNER_PROBE_PATH | Should -Exist
  }

  It "installs the update after the app quits, and starts the app again, also when a policy refuses it" -Skip:(-not $onDisposableRunner) {
    $id = [guid]::NewGuid().ToString("N").Substring(0, 8)
    $script:root = Join-Path $env:RUNNER_TEMP "gpupdate-$id"
    $script:sample = Join-Path $script:root "sample"
    $script:manifestPath = Join-Path $script:sample "package.manifest.json"
    $script:pipeline = Join-Path $script:repoRoot "scripts\run-packaging-pipeline.ps1"
    # A non-ASCII folder, as some user names give: msiexec and cmd.exe use it too.
    $script:updates = Join-Path $script:root ("Jos" + [char]0x00E9)
    $script:template = Join-Path $script:root "plan-template.json"
    $versionFile = Join-Path $env:LOCALAPPDATA "GpUpdate$id\app\SampleGNUstepApp.app\Resources\update-version.txt"
    $codes = @()
    $windows = @()
    # Made and removed below, so a machine that has the key already isn't used.
    $policyKey = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Installer"
    $policyKey | Should -Not -Exist

    try {
      # A copy of the sample app under names and an upgrade code of its own.
      New-Item -ItemType Directory -Path $script:sample, $script:updates | Out-Null
      foreach ($name in @("scripts", "src", "package.manifest.json")) {
        Copy-Item -Recurse -LiteralPath (Join-Path $script:repoRoot "examples\sample-gui\$name") -Destination $script:sample
      }
      $manifest = Get-Content -Raw -LiteralPath $script:manifestPath | ConvertFrom-Json -AsHashtable
      $manifest["package"]["name"] = "GpUpdate$id"
      $manifest["integrations"]["shortcutName"] = "GpUpdate $id"
      $manifest["integrations"].Remove("fileAssociations")
      $manifest["validation"]["smoke"]["enabled"] = $false
      $msi = $manifest["backends"]["msi"]
      $msi["upgradeCode"] = [guid]::NewGuid().ToString().ToUpperInvariant()
      $msi["productName"] = "GpUpdate $id"
      $msi["shortcutName"] = "GpUpdate $id"
      $msi["installDirectoryName"] = "GpUpdate$id"
      $manifest | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $script:manifestPath
      & $script:pipeline -Manifest $script:manifestPath -Backend msi -SkipHostPreflight -SkipProvision -SkipSharedValidation -SkipPackage -SkipBackendValidation | Out-Host

      $oldMsi = Join-Path $script:root "old.msi"
      $newMsi = Join-Path $script:root "new.msi"
      New-GpSampleMsi -Version "1.0.0" -Destination $oldMsi
      New-GpSampleMsi -Version "1.1.0" -Destination $newMsi
      $oldCode = Get-GpMsiPackageProperty -Path $oldMsi -Name "ProductCode"
      $newCode = Get-GpMsiPackageProperty -Path $newMsi -Name "ProductCode"
      $codes = @($newCode, $oldCode)
      foreach ($code in $codes) { Get-GpProductState $code | Should -Be -1 }

      # Stands in for the app's launcher, and records that it was started.
      $restarted = Join-Path $script:root "restarted.txt"
      $launcher = Join-Path $script:root "launcher.cmd"
      Set-Content -LiteralPath $launcher -Value @("@echo started> `"$restarted`"", "@exit")

      $packageId = "com.example.GpUpdate$id"
      $sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $newMsi).Hash.ToLowerInvariant()
      $message = Join-Path $script:root "message.bin"
      [System.IO.File]::WriteAllText($message, (@("gnustep-packager-update-v1", $packageId, "1.1.0", "stable", "windows-x64", $sha256) -join "`n"))
      [ordered]@{
        formatVersion = 1
        package = [ordered]@{ id = $packageId; backend = "msi"; currentVersion = "1.0.0"; channel = "stable"; publicEDKey = "Ll6BcPIwCiJWeu8fUhAG52rU62luKpZdTNsdJBfgxIs=" }
        release = [ordered]@{ version = "1.1.0" }
        asset = [ordered]@{
          backend = "msi"; platform = "windows-x64"; kind = "msi"; name = "GpUpdate-1.1.0.msi"
          url = ([System.Uri]::new($newMsi)).AbsoluteUri; sha256 = $sha256
          edSignature = Get-GpTestSignature $newMsi; versionSignature = Get-GpTestSignature $message
        }
        execution = [ordered]@{ stateFile = (Join-Path $script:updates "update-state.json"); workingRoot = $script:updates; relaunchExecutablePath = $launcher }
      } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $script:template

      Invoke-GpTestMsiExec -Action "/i" -Target $oldMsi -Log (Join-Path $script:root "install.log")
      Get-Content -LiteralPath $versionFile | Should -Be "1.0.0"

      # A policy on the computer forbids Windows Installer: the update fails with 1625, the old
      # version stays and starts again, and its launch reports the failure.
      $windows = @(Start-GpTestWindow)
      New-Item -Path $policyKey -Force | Out-Null
      New-ItemProperty -LiteralPath $policyKey -Name "DisableMsi" -PropertyType DWord -Value 2 | Out-Null
      $windows[0].StandardInput.WriteLine()
      $windows[0].StandardOutput.ReadLine() | Should -Be "quit"
      Wait-GpTestRestart -Marker $restarted
      $state = Get-Content -Raw -LiteralPath (Join-Path $script:updates "update-state.json") | ConvertFrom-Json
      $state.status | Should -Be "failed"
      $state.error.exitCode | Should -Be 1625
      Get-Content -LiteralPath $versionFile | Should -Be "1.0.0"
      & $env:GP_UPDATE_OWNER_PROBE_PATH launch $script:updates | Should -Be "failed"
      Remove-Item -LiteralPath $policyKey -Recurse
      Remove-Item -LiteralPath $restarted

      # Two windows prepare the update. The first is refused, because the second did so after it.
      $windows = @((Start-GpTestWindow), (Start-GpTestWindow))
      $windows[0].StandardInput.WriteLine()
      $windows[0].StandardOutput.ReadLine() | Should -BeLike "refused: Another window*"
      Get-Content -LiteralPath $versionFile | Should -Be "1.0.0"
      Test-Path -LiteralPath $restarted | Should -BeFalse

      # The second installs its own.
      $windows[1].StandardInput.WriteLine()
      $windows[1].StandardOutput.ReadLine() | Should -Be "quit"
      Wait-GpTestRestart -Marker $restarted
      (Get-Content -Raw -LiteralPath (Join-Path $script:updates "update-state.json") | ConvertFrom-Json).status | Should -Be "completed"
      Get-Content -LiteralPath $versionFile | Should -Be "1.1.0"
      Get-GpProductState $newCode | Should -Be 5
      Get-GpProductState $oldCode | Should -Be -1

      # The app's next launch has nothing to report, and clears the plan.
      & $env:GP_UPDATE_OWNER_PROBE_PATH launch $script:updates | Should -Be "none"
      Test-Path -LiteralPath (Join-Path $script:updates "update-plan.json") | Should -BeFalse
    } finally {
      foreach ($window in $windows) { if (-not $window.HasExited) { $window.Kill() } }
      if (Test-Path -LiteralPath $policyKey) { Remove-Item -LiteralPath $policyKey -Recurse }
      # Only what this test installed, by product code.
      foreach ($code in $codes) {
        if ((Get-GpProductState $code) -eq 5) { Invoke-GpTestMsiExec -Action "/x" -Target $code -Log (Join-Path $script:root "uninstall.log") }
      }
    }
  }
}
