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

    # A copy of the MSI whose installation fails at its very end, when the old version has been
    # removed and the new files are in place: a deferred step that returns 1, just before
    # InstallFinalize. Windows Installer then undoes what it did.
    function New-GpFailingMsi {
      param([string]$Source, [string]$Destination)
      Copy-Item -LiteralPath $Source -Destination $Destination
      $call = {
        param($Object, [string]$Name, [System.Reflection.BindingFlags]$Kind, [object[]]$Arguments)
        return , $Object.GetType().InvokeMember($Name, $Kind, $null, $Object, $Arguments)
      }
      $installer = New-Object -ComObject WindowsInstaller.Installer
      # 1: changes are kept by Commit.
      $database = & $call $installer "OpenDatabase" InvokeMethod @($Destination, 1)
      # Runs a query, and returns the first record or nothing.
      $query = {
        param([string]$Sql)
        $view = & $call $database "OpenView" InvokeMethod @($Sql)
        & $call $view "Execute" InvokeMethod @() | Out-Null
        $record = if ($Sql.StartsWith("SELECT")) { & $call $view "Fetch" InvokeMethod @() }
        & $call $view "Close" InvokeMethod @() | Out-Null
        return $record
      }
      try {
        $record = & $query "SELECT ``Sequence`` FROM ``InstallExecuteSequence`` WHERE ``Action`` = 'InstallFinalize'"
        $sequence = [int](& $call $record "IntegerData" GetProperty @(1)) - 1
        # An MSI without custom actions has no table for them.
        if ($null -eq (& $query "SELECT ``Name`` FROM ``_Tables`` WHERE ``Name`` = 'CustomAction'")) {
          & $query "CREATE TABLE ``CustomAction`` (``Action`` CHAR(72) NOT NULL, ``Type`` SHORT NOT NULL, ``Source`` CHAR(72), ``Target`` CHAR(255), ``ExtendedType`` LONG PRIMARY KEY ``Action``)"
        }
        # 1058: a program in a folder (34), run as a deferred step (1024).
        & $query "INSERT INTO ``CustomAction`` (``Action``, ``Type``, ``Source``, ``Target``) VALUES ('GpTestFail', 1058, 'TARGETDIR', '[%ComSpec] /c exit 1')"
        & $query "INSERT INTO ``InstallExecuteSequence`` (``Action``, ``Condition``, ``Sequence``) VALUES ('GpTestFail', 'NOT REMOVE', $sequence)"
        # A package code of its own, as every MSI file needs.
        $summary = & $call $database "SummaryInformation" GetProperty @(1)
        & $call $summary "Property" SetProperty @(9, [guid]::NewGuid().ToString("B").ToUpperInvariant()) | Out-Null
        & $call $summary "Persist" InvokeMethod @() | Out-Null
        & $call $database "Commit" InvokeMethod @() | Out-Null
      } finally {
        # Until every object is gone, the file stays open.
        $record = $summary = $database = $installer = $null
        [System.GC]::Collect()
        [System.GC]::WaitForPendingFinalizers()
      }
    }

    # What the app gives the updater for a release with this MSI.
    function Set-GpTestPlan {
      param([string]$Msi, [string]$AssetName)
      $sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $Msi).Hash.ToLowerInvariant()
      $message = Join-Path $script:root "message.bin"
      [System.IO.File]::WriteAllText($message, (@("gnustep-packager-update-v1", $script:packageId, "1.1.0", "stable", "windows-x64", $sha256) -join "`n"))
      [ordered]@{
        formatVersion = 1
        package = [ordered]@{ id = $script:packageId; backend = "msi"; currentVersion = "1.0.0"; channel = "stable"; publicEDKey = "Ll6BcPIwCiJWeu8fUhAG52rU62luKpZdTNsdJBfgxIs=" }
        release = [ordered]@{ version = "1.1.0" }
        asset = [ordered]@{
          backend = "msi"; platform = "windows-x64"; kind = "msi"; name = $AssetName
          url = ([System.Uri]::new($Msi)).AbsoluteUri; sha256 = $sha256
          edSignature = Get-GpTestSignature $Msi; versionSignature = Get-GpTestSignature $message
        }
        execution = [ordered]@{ stateFile = (Join-Path $script:updates "update-state.json"); workingRoot = $script:updates; relaunchExecutablePath = $script:launcher }
      } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $script:template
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

    # Everything the installed app consists of, as text, so two moments can be compared.
    function Get-GpTestInstallation {
      $registration = Get-GpMsiInstalledRegistration -Config $script:config
      $shell = New-Object -ComObject WScript.Shell
      $shortcut = @($registration.Found | Where-Object { $_.Kind -eq "shortcut" } | ForEach-Object { $shell.CreateShortcut($_.Target).TargetPath })
      return [pscustomobject]@{
        Products = @(Get-GpMsiRelatedProductCodes -UpgradeCode (ConvertTo-GpMsiGuid -Value $script:config.UpgradeCode -What "upgradeCode"))
        Missing = @($registration.Missing)
        Registration = @($registration.Found | ForEach-Object { "$($_.Kind) $($_.Target) $($_.Value)" }) + $shortcut
        Names = @(Get-ChildItem -LiteralPath $script:installRoot -Recurse -File -Force | ForEach-Object { [System.IO.Path]::GetRelativePath($script:installRoot, $_.FullName) } | Sort-Object)
        Files = @(Get-ChildItem -LiteralPath $script:installRoot -Recurse -File -Force | Sort-Object FullName | ForEach-Object { "$((Get-FileHash -Algorithm SHA256 -LiteralPath $_.FullName).Hash) $([System.IO.Path]::GetRelativePath($script:installRoot, $_.FullName))" })
      }
    }

    # The user's own files and settings, which no update may touch.
    function Assert-GpTestUserData {
      foreach ($file in $script:userFiles) { Get-Content -LiteralPath $file | Should -Be "the user's own" }
      (Get-ItemProperty -LiteralPath $script:userKey).Setting | Should -Be "the user's own"
    }

    # Starts the installed app itself, as its shortcut does, and closes it.
    function Assert-GpTestAppStarts {
      Invoke-GpMsiSmokeLaunch -LauncherPath (Join-Path $script:installRoot $script:config.LauncherFileName) -AppPath (Join-Path $script:installRoot "app\SampleGNUstepApp.app\SampleGNUstepApp.exe") -WorkingDirectory $script:installRoot -LogPath (Join-Path $script:root "launch.log")
    }

    # The window quits, and the helper tries the update and starts the stand-in again.
    function Invoke-GpTestFailingUpdate {
      param([int]$ExitCode)
      $script:windows[0].StandardInput.WriteLine()
      $script:windows[0].StandardOutput.ReadLine() | Should -Be "quit"
      Wait-GpTestRestart -Marker $script:restarted
      $state = Get-Content -Raw -LiteralPath (Join-Path $script:updates "update-state.json") | ConvertFrom-Json
      $state.status | Should -Be "failed"
      $state.error.exitCode | Should -Be $ExitCode
    }

    $script:windows = @()
    $script:codes = @()
    $script:restarted = Join-Path ([System.IO.Path]::GetTempPath()) "gpupdate-none"
    $script:policyKey = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Installer"
    $script:policyMade = $false
    if (-not $IsWindows -or $env:GITHUB_ACTIONS -ne "true" -or $env:RUNNER_ENVIRONMENT -ne "github-hosted") { return }

    $id = [guid]::NewGuid().ToString("N").Substring(0, 8)
    $script:root = Join-Path $env:RUNNER_TEMP "gpupdate-$id"
    $script:sample = Join-Path $script:root "sample"
    $script:manifestPath = Join-Path $script:sample "package.manifest.json"
    $script:pipeline = Join-Path $script:repoRoot "scripts\run-packaging-pipeline.ps1"
    # A non-ASCII folder, as some user names give: msiexec and cmd.exe use it too.
    $script:updates = Join-Path $script:root ("Jos" + [char]0x00E9)
    $script:template = Join-Path $script:root "plan-template.json"
    $script:packageId = "com.example.GpUpdate$id"
    $script:installRoot = Join-Path $env:LOCALAPPDATA "GpUpdate$id"
    $script:versionFile = Join-Path $script:installRoot "app\SampleGNUstepApp.app\Resources\update-version.txt"
    $script:userFiles = @((Join-Path $env:APPDATA "GpUpdate$id\settings.txt"), (Join-Path $script:installRoot "user-note.txt"))
    $script:userKey = "HKCU:\Software\GpUpdate$id-user"

    # A copy of the sample app under names, a link scheme and an upgrade code of its own.
    New-Item -ItemType Directory -Path $script:sample, $script:updates | Out-Null
    foreach ($name in @("scripts", "src", "package.manifest.json")) {
      Copy-Item -Recurse -LiteralPath (Join-Path $script:repoRoot "examples\sample-gui\$name") -Destination $script:sample
    }
    $manifest = Get-Content -Raw -LiteralPath $script:manifestPath | ConvertFrom-Json -AsHashtable
    $manifest["package"]["name"] = "GpUpdate$id"
    $manifest["integrations"]["shortcutName"] = "GpUpdate $id"
    $manifest["integrations"]["urlSchemes"][0]["scheme"] = "gp-update-$id"
    $manifest["validation"]["smoke"]["enabled"] = $false
    $msi = $manifest["backends"]["msi"]
    $msi["upgradeCode"] = [guid]::NewGuid().ToString().ToUpperInvariant()
    $msi["productName"] = "GpUpdate $id"
    $msi["shortcutName"] = "GpUpdate $id"
    $msi["installDirectoryName"] = "GpUpdate$id"
    $msi["launcherFileName"] = "GpUpdate$id.exe"
    $manifest | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $script:manifestPath
    & $script:pipeline -Manifest $script:manifestPath -Backend msi -SkipHostPreflight -SkipProvision -SkipSharedValidation -SkipPackage -SkipBackendValidation | Out-Host
    $script:config = Get-GpMsiConfig -Context (Get-GpManifestContext -Path $script:manifestPath -PackageVersion "1.0.0" -Backend "msi")

    $script:oldMsi = Join-Path $script:root "old.msi"
    $script:newMsi = Join-Path $script:root "new.msi"
    New-GpSampleMsi -Version "1.0.0" -Destination $script:oldMsi
    New-GpSampleMsi -Version "1.1.0" -Destination $script:newMsi
    $script:oldCode = Get-GpMsiPackageProperty -Path $script:oldMsi -Name "ProductCode"
    $script:newCode = Get-GpMsiPackageProperty -Path $script:newMsi -Name "ProductCode"
    $script:codes = @($script:newCode, $script:oldCode)

    # Stands in for the app's launcher, and records that the helper started it.
    $script:restarted = Join-Path $script:root "restarted.txt"
    $script:launcher = Join-Path $script:root "launcher.cmd"
    Set-Content -LiteralPath $script:launcher -Value @("@echo started> `"$($script:restarted)`"", "@exit")
  }

  AfterEach {
    foreach ($window in $script:windows) { if (-not $window.HasExited) { $window.Kill() } }
    $script:windows = @()
    if (Test-Path -LiteralPath $script:restarted) { Remove-Item -LiteralPath $script:restarted }
    if ($script:policyMade) {
      Remove-Item -LiteralPath $script:policyKey -Recurse
      $script:policyMade = $false
    }
  }

  AfterAll {
    # Only what this test installed, by product code.
    foreach ($code in $script:codes) {
      if ((Get-GpProductState $code) -eq 5) { Invoke-GpTestMsiExec -Action "/x" -Target $code -Log (Join-Path $script:root "uninstall.log") }
    }
  }

  It "has the updater's test programs" -Skip:(-not $onDisposableRunner) {
    $env:GP_UPDATE_HELPER_PATH | Should -Exist
    $env:GP_UPDATE_OWNER_PROBE_PATH | Should -Exist
  }

  # The tests below continue from one another, in this order.
  It "clean install: everything is registered and the app starts" -Skip:(-not $onDisposableRunner) {
    foreach ($code in $script:codes) { Get-GpProductState $code | Should -Be -1 }
    Invoke-GpTestMsiExec -Action "/i" -Target $script:oldMsi -Log (Join-Path $script:root "install.log")
    Get-Content -LiteralPath $script:versionFile | Should -Be "1.0.0"

    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $script:userFiles[0]) | Out-Null
    foreach ($file in $script:userFiles) { Set-Content -LiteralPath $file -Value "the user's own" }
    New-Item -Path $script:userKey | Out-Null
    New-ItemProperty -LiteralPath $script:userKey -Name "Setting" -Value "the user's own" | Out-Null

    $script:installed = Get-GpTestInstallation
    $script:installed.Products | Should -Be @($script:oldCode)
    $script:installed.Missing | Should -BeNullOrEmpty
    # The shortcut and what it starts, the link scheme, and the Open with entry.
    $script:installed.Registration.Count | Should -Be 4
    Assert-GpTestAppStarts
  }

  # A policy on the computer forbids Windows Installer: the update fails with 1625.
  It "refused update: the old version stays and starts again" -Skip:(-not $onDisposableRunner) {
    # Made and removed here, so a machine that has the key already isn't used.
    $script:policyKey | Should -Not -Exist
    Set-GpTestPlan -Msi $script:newMsi -AssetName "GpUpdate-1.1.0.msi"
    $script:windows = @(Start-GpTestWindow)
    New-Item -Path $script:policyKey -Force | Out-Null
    $script:policyMade = $true
    New-ItemProperty -LiteralPath $script:policyKey -Name "DisableMsi" -PropertyType DWord -Value 2 | Out-Null
    Invoke-GpTestFailingUpdate -ExitCode 1625
    Get-Content -LiteralPath $script:versionFile | Should -Be "1.0.0"
    & $env:GP_UPDATE_OWNER_PROBE_PATH launch $script:updates | Should -Be "failed"
  }

  It "late failure: the old version is put back whole, and starts again" -Skip:(-not $onDisposableRunner) {
    $failingMsi = Join-Path $script:root "failing.msi"
    New-GpFailingMsi -Source $script:newMsi -Destination $failingMsi
    Set-GpTestPlan -Msi $failingMsi -AssetName "GpUpdate-1.1.0-failing.msi"
    $script:windows = @(Start-GpTestWindow)
    Invoke-GpTestFailingUpdate -ExitCode 1603
    # It got as far as removing the old version, and the step that fails.
    $log = Get-Content -Raw -LiteralPath (Join-Path $script:updates "msiexec.log")
    $log | Should -Match "Action start [^\r\n]*: RemoveExistingProducts"
    $log | Should -Match "GpTestFail"

    $script:versionFile | Should -Exist -Because "the old version should be back"
    Get-Content -LiteralPath $script:versionFile | Should -Be "1.0.0"
    Get-GpProductState $script:newCode | Should -Be -1
    $now = Get-GpTestInstallation
    $now.Products | Should -Be $script:installed.Products
    $now.Missing | Should -BeNullOrEmpty
    $now.Registration | Should -Be $script:installed.Registration
    $now.Files | Should -Be $script:installed.Files
    Assert-GpTestUserData
    Assert-GpTestAppStarts
    & $env:GP_UPDATE_OWNER_PROBE_PATH launch $script:updates | Should -Be "failed"
  }

  It "good update after that: the new version replaces the old one and starts" -Skip:(-not $onDisposableRunner) {
    # Two windows prepare the update. The first is refused, because the second did so after it.
    Set-GpTestPlan -Msi $script:newMsi -AssetName "GpUpdate-1.1.0.msi"
    $script:windows = @((Start-GpTestWindow), (Start-GpTestWindow))
    $script:windows[0].StandardInput.WriteLine()
    $script:windows[0].StandardOutput.ReadLine() | Should -BeLike "refused: Another window*"
    Get-Content -LiteralPath $script:versionFile | Should -Be "1.0.0"
    Test-Path -LiteralPath $script:restarted | Should -BeFalse

    # The second installs its own.
    $script:windows[1].StandardInput.WriteLine()
    $script:windows[1].StandardOutput.ReadLine() | Should -Be "quit"
    Wait-GpTestRestart -Marker $script:restarted
    (Get-Content -Raw -LiteralPath (Join-Path $script:updates "update-state.json") | ConvertFrom-Json).status | Should -Be "completed"
    Get-Content -LiteralPath $script:versionFile | Should -Be "1.1.0"
    Get-GpProductState $script:oldCode | Should -Be -1
    $now = Get-GpTestInstallation
    $now.Products | Should -Be @($script:newCode)
    $now.Missing | Should -BeNullOrEmpty
    $now.Registration | Should -Be $script:installed.Registration
    # Both versions have the same files, apart from the contents of some.
    $now.Names | Should -Be $script:installed.Names
    Assert-GpTestUserData
    Assert-GpTestAppStarts

    # The app's next launch has nothing to report, and clears the plan.
    & $env:GP_UPDATE_OWNER_PROBE_PATH launch $script:updates | Should -Be "none"
    Test-Path -LiteralPath (Join-Path $script:updates "update-plan.json") | Should -BeFalse
  }
}
