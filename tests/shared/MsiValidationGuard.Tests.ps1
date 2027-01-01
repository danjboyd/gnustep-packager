Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Windows Installer and msiexec are replaced throughout: these tests install and remove nothing.
Describe "MSI validation guard" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "../.."))
    . (Join-Path $script:repoRoot "scripts/lib/core.ps1")
    . (Join-Path $script:repoRoot "backends/msi/lib/msi.ps1")

    $script:productCode = "{11111111-2222-3333-4444-555555555555}"
    $script:otherProduct = "{99999999-8888-7777-6666-555555555555}"
    $script:upgradeCode = "{ABCDEFAB-1234-1234-1234-ABCDEFABCDEF}"

    function Invoke-GpGuardedValidation {
      Invoke-GpMsiValidation -Context ([pscustomobject]@{ Manifest = @{}; ManifestPath = "test.json" }) -LogPath $script:log
    }

    # The error message of a validation that is expected to fail.
    function Get-GpGuardFailure {
      try { Invoke-GpGuardedValidation | Out-Null } catch { return $_.Exception.Message }
      throw "The validation should have failed."
    }

    function Get-GpGuardLog { return (Get-Content -Raw -LiteralPath $script:log) }
  }

  BeforeEach {
    $script:root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp msiguard " + [guid]::NewGuid().ToString("N"))
    $script:install = Join-Path $script:root "install"
    $script:log = Join-Path $script:root "validation/validate.log"
    $script:msi = Join-Path $script:root "app.msi"
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $script:log) | Out-Null
    Set-Content -LiteralPath $script:msi -Value "not an installer"

    $script:related = @()
    $script:state = -1
    $script:packageUpgradeCode = $script:upgradeCode
    $script:installExitCode = 0
    $script:installLeavesState = 5
    $script:logArguments = [System.Collections.Generic.List[string]]::new()
    $script:uninstallExitCode = 0
    $script:contractIssues = $false
    $script:msiexec = [System.Collections.Generic.List[string]]::new()
    $script:warnings = [System.Collections.Generic.List[string]]::new()

    Mock Get-GpMsiPackageProperty { if ($Name -eq "ProductCode") { $script:productCode } else { $script:packageUpgradeCode } }
    Mock Get-GpMsiRelatedProductCodes { $script:related }
    Mock Get-GpMsiProductState { $script:state }
    Mock Invoke-GpMsiExec {
      $script:msiexec.Add(($ArgumentList[0..1] -join " "))
      $script:logArguments.Add($ArgumentList[-1])
      if ($ArgumentList[0] -eq "/i") {
        $script:state = $script:installLeavesState
        if ($script:installLeavesState -eq 5) {
          foreach ($path in @("MyApp.exe", "app/MyApp.exe", "runtime/bin/x.dll")) {
            New-Item -ItemType File -Force -Path (Join-Path $script:install $path) | Out-Null
          }
        }
        return $script:installExitCode
      }
      if ($script:uninstallExitCode -eq 0) {
        $script:state = -1
        Remove-Item -Recurse -Force -LiteralPath $script:install
      }
      return $script:uninstallExitCode
    }
    Mock Write-Warning { $script:warnings.Add($Message) }

    Mock Get-GpMsiConfig {
      [pscustomobject]@{
        ProductName = "My App"
        UpgradeCode = "abcdefab-1234-1234-1234-abcdefabcdef"
        LauncherFileName = "MyApp.exe"
        RuntimeRootRelative = "runtime"
        IgnoredRuntimeDependencies = @()
        ArtifactPlan = [pscustomobject]@{ ArtifactPath = $script:msi }
      }
    }
    # What the install registers is checked by tests of its own, below.
    $script:registration = [pscustomobject]@{ Found = @([pscustomobject]@{ Kind = "shortcut"; Target = (Join-Path $script:root "My App.lnk"); Value = $null }); Missing = [string[]]@() }
    Mock Get-GpMsiInstalledRegistration { $script:registration }
    Mock Get-GpValidationPlan { [pscustomobject]@{ Enabled = $false; TimeoutSeconds = 1; StayAliveSeconds = 0 } }
    Mock Get-GpLaunchContract { [pscustomobject]@{ EntryRelativePath = "app/MyApp.exe" } }
    Mock Get-GpBackendSupport { [pscustomobject]@{ Supported = $true; HostPlatform = "windows"; RequiredPlatform = "windows" } }
    Mock Get-GpMsiInstallPathGuess { $script:install }
    Mock Assert-GpArtifactSizeBudget { $null }
    Mock Get-GpTlsCaBundleStatus { [pscustomobject]@{ Warning = $null; Source = $null } }
    Mock Invoke-GpPackageContractAssertions { [pscustomobject]@{ Lines = @(); HasIssues = $script:contractIssues } }
    Mock Get-GpMsiRuntimeClosureAnalysis { [pscustomobject]@{ MissingDependencyNames = @() } }
    Mock Get-GpMsiMissingDependencySummaryLines { @() }
    Mock Resolve-GpMsiRuntimeClosureResult { [pscustomobject]@{ IgnoredDependencies = @(); UnresolvedDependencies = @() } }
    Mock Invoke-GpMsiSmokeLaunch { }
  }

  AfterEach {
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue -LiteralPath $script:root
  }

  It "installs and uninstalls when nothing is installed" {
    (Invoke-GpGuardedValidation).Mode | Should -Be "execute"

    # The test folder's name has spaces, so both log paths must be quoted.
    $script:logArguments | Should -Be @("`"$(Join-Path $script:root 'validation/install.log')`"", "`"$(Join-Path $script:root 'validation/uninstall.log')`"")
    $script:msiexec | Should -Be @("/i `"$($script:msi)`"", "/x $($script:productCode)")
    $script:warnings.Count | Should -Be 0
  }

  It "refuses when a related product is installed, for this user or the machine" {
    $script:related = @($script:otherProduct)

    $message = Get-GpGuardFailure

    $message | Should -BeLike "*already installed*$($script:otherProduct)*-SkipBackendValidation*"
    $script:msiexec.Count | Should -Be 0
  }

  It "refuses when this exact package is known in state <KnownState>" -ForEach @(@{ KnownState = 5 }, @{ KnownState = 2 }, @{ KnownState = 1 }, @{ KnownState = -6 }) {
    $script:state = $KnownState

    Get-GpGuardFailure | Should -BeLike "*already knows this package*state $KnownState*"
    $script:msiexec.Count | Should -Be 0
  }

  It "refuses when the products can't be listed" {
    Mock Get-GpMsiRelatedProductCodes { throw "injected: error 1610" }

    Get-GpGuardFailure | Should -BeLike "*can't tell*injected: error 1610*nothing was installed*"
    $script:msiexec.Count | Should -Be 0
  }

  It "refuses when the package can't be read" {
    Mock Get-GpMsiPackageProperty { throw "injected: not a database" }

    Get-GpGuardFailure | Should -BeLike "*can't tell*injected: not a database*"
    $script:msiexec.Count | Should -Be 0
  }

  It "refuses when the package's upgrade code is '<Code>'" -ForEach @(@{ Code = "{ABCDEFAB-0000-0000-0000-ABCDEFABCDEF}" }, @{ Code = "" }, @{ Code = "nonsense" }) {
    $script:packageUpgradeCode = $Code

    Get-GpGuardFailure | Should -BeLike "*can't tell*"
    $script:msiexec.Count | Should -Be 0
  }

  It "refuses, and leaves the files, when a copy Windows Installer doesn't know is in the install folder" {
    $copy = Join-Path $script:install "MyApp.exe"
    New-Item -ItemType File -Force -Path $copy | Out-Null

    Get-GpGuardFailure | Should -BeLike "*files are already there*"
    $script:msiexec.Count | Should -Be 0
    Test-Path -LiteralPath $copy | Should -BeTrue
  }

  It "refuses when the install folder can't be read" {
    # Pester 6 needs a default for calls the filter doesn't match.
    Mock Test-Path { $true }
    Mock Test-Path { throw "injected: access denied" } -ParameterFilter { $ErrorAction -eq "Stop" }

    Get-GpGuardFailure | Should -BeLike "*can't tell*injected: access denied*"
    $script:msiexec.Count | Should -Be 0
  }

  It "removes nothing when it failed before msiexec started, whatever is installed by then" {
    # Another installer registers the product, and this run's msiexec never starts.
    Mock Invoke-GpMsiExec { $script:msiexec.Add($ArgumentList[0]); $script:state = 5; throw "injected: cannot start" }

    Get-GpGuardFailure | Should -BeLike "*injected: cannot start*"
    $script:msiexec | Should -Not -Contain "/x"
    $script:msiexec.Count | Should -Be 1
    $script:warnings.Count | Should -Be 1
    $script:warnings[0] | Should -BeLike "*isn't certain that this run installed it*state 5*"
  }

  It "removes nothing when its install failed but the product is installed" {
    $script:installExitCode = 1618

    Get-GpGuardFailure | Should -BeLike "*install failed with exit code 1618*"
    $script:msiexec | Should -Be @("/i `"$($script:msi)`"")
    $script:warnings.Count | Should -Be 1
    $script:warnings[0] | Should -BeLike "*isn't certain that this run installed it*state 5*"
  }

  It "removes nothing when the install reported success but the product isn't installed as expected" {
    $script:installLeavesState = 1

    Get-GpGuardFailure | Should -BeLike "*reported success*state 1*"
    $script:msiexec | Should -Be @("/i `"$($script:msi)`"")
    $script:warnings.Count | Should -Be 1
  }

  It "removes nothing when the state can't be read after the install" {
    $script:queries = 0
    Mock Get-GpMsiProductState { $script:queries++; if ($script:queries -gt 1) { throw "injected: state unknown" }; -1 }

    Get-GpGuardFailure | Should -BeLike "*injected: state unknown*"
    $script:msiexec | Should -Be @("/i `"$($script:msi)`"")
    $script:warnings.Count | Should -Be 1
  }

  It "doesn't uninstall a product whose state changed during the checks" {
    Mock Get-GpMsiMissingDependencySummaryLines { $script:state = 1; @() }

    Get-GpGuardFailure | Should -BeLike "*changed during validation*state 1*"
    $script:msiexec | Should -Be @("/i `"$($script:msi)`"")
    $script:warnings.Count | Should -Be 1
  }

  It "removes nothing when the final state check <Case>, even if the product is installed again after it" -ForEach @(
    @{ Case = "finds a change"; CheckResult = 1; Expected = "*changed during validation*state 1*" }
    @{ Case = "throws"; CheckResult = $null; Expected = "*injected: final check failed*" }
  ) {
    # Unknown before the install, installed after it, then the final check, then the clean-up's own check.
    $script:thirdState = $CheckResult
    $script:queries = 0
    Mock Get-GpMsiProductState {
      $script:queries++
      if ($script:queries -eq 1) { return -1 }
      if ($script:queries -ne 3) { return 5 }
      if ($null -eq $script:thirdState) { throw "injected: final check failed" }
      return $script:thirdState
    }

    Get-GpGuardFailure | Should -BeLike $Expected
    $script:queries | Should -Be 4
    $script:msiexec | Should -Be @("/i `"$($script:msi)`"")
    $script:warnings.Count | Should -Be 1
    $script:warnings[0] | Should -BeLike "*isn't certain that this run installed it*state 5*"
  }

  It "uninstalls by product code, and reports the first failure, when a check fails after the install" {
    $script:contractIssues = $true

    Get-GpGuardFailure | Should -BeLike "*contract drift*"
    $script:msiexec | Should -Be @("/i `"$($script:msi)`"", "/x $($script:productCode)")
    $script:warnings.Count | Should -Be 0
    Get-GpGuardLog | Should -BeLike "*Clean-up: uninstalled $($script:productCode)*"
  }

  It "cleans up an install that succeeded but asks for a restart" {
    $script:installExitCode = 3010

    Get-GpGuardFailure | Should -BeLike "*install failed with exit code 3010*"
    $script:msiexec | Should -Be @("/i `"$($script:msi)`"", "/x $($script:productCode)")
  }

  It "removes nothing when the install failed and left nothing" {
    $script:installExitCode = 1603
    $script:installLeavesState = -1

    Get-GpGuardFailure | Should -BeLike "*install failed with exit code 1603*"
    $script:msiexec | Should -Be @("/i `"$($script:msi)`"")
    $script:warnings.Count | Should -Be 0
  }

  It "leaves a product in an unclear state alone, and says so separately" {
    $script:installExitCode = 1603
    $script:installLeavesState = 2

    Get-GpGuardFailure | Should -BeLike "*install failed with exit code 1603*"
    $script:msiexec | Should -Be @("/i `"$($script:msi)`"")
    $script:warnings.Count | Should -Be 1
    $script:warnings[0] | Should -BeLike "*may still be installed*state 2*"
  }

  It "keeps the first failure when the clean-up fails too" {
    $script:contractIssues = $true
    $script:uninstallExitCode = 1618

    $message = Get-GpGuardFailure

    $message | Should -BeLike "*contract drift*"
    $message | Should -Not -BeLike "*1618*"
    $script:warnings.Count | Should -Be 1
    $script:warnings[0] | Should -BeLike "*may still be installed*exit code 1618*"
  }

  It "doesn't uninstall twice when the uninstall itself fails" {
    $script:uninstallExitCode = 1603

    Get-GpGuardFailure | Should -BeLike "*uninstall failed with exit code 1603*"
    $script:msiexec.Count | Should -Be 2
  }

  It "fails, and cleans up, when the install didn't register the app" {
    $script:registration = [pscustomobject]@{ Found = @(); Missing = [string[]]@("the Start menu shortcut (X)") }
    Get-GpGuardFailure | Should -BeLike "The install didn't register the Start menu shortcut (X).*"
    $script:state | Should -Be -1
  }

  It "fails when the app is still registered after the uninstall" {
    Set-Content -LiteralPath (Join-Path $script:root "My App.lnk") -Value "left"
    Get-GpGuardFailure | Should -BeLike "Still registered after MSI uninstall: *My App.lnk.*"
  }

  It "warns about files the app left in the install folder" {
    Mock Get-GpMsiMissingDependencySummaryLines { New-Item -ItemType File -Path (Join-Path $script:install "cache.db") | Out-Null; @() }
    Mock Invoke-GpMsiExec {
      if ($ArgumentList[0] -eq "/x") {
        $script:state = -1
        Get-ChildItem -LiteralPath $script:install -Recurse -File | Where-Object Name -ne "cache.db" | Remove-Item
        return 0
      }
      foreach ($path in @("MyApp.exe", "app/MyApp.exe", "runtime/bin/x.dll")) { New-Item -ItemType File -Force -Path (Join-Path $script:install $path) | Out-Null }
      $script:state = 5
      return 0
    }
    Invoke-GpGuardedValidation | Out-Null
    $script:warnings | Should -HaveCount 1
    $script:warnings[0] | Should -BeLike "1 file(s) stay in*cache.db*"
  }

  It "asks Windows Installer nothing, and installs nothing, on a dry run" {
    $result = Invoke-GpMsiValidation -Context ([pscustomobject]@{ Manifest = @{}; ManifestPath = "test.json" }) -DryRun -LogPath $script:log

    $result.Mode | Should -Be "dry-run"
    $script:msiexec.Count | Should -Be 0
    Should -Invoke Get-GpMsiPackageProperty -Times 0 -Exactly
  }
}

Describe "What an installed MSI registers" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "../.."))
    . (Join-Path $script:repoRoot "scripts/lib/core.ps1")
    . (Join-Path $script:repoRoot "backends/msi/lib/msi.ps1")
  }

  BeforeEach {
    $script:folder = Join-Path ([System.IO.Path]::GetTempPath()) ("gp msireg " + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $script:folder | Out-Null
    $script:launcher = Join-Path $script:folder "MyApp.exe"
    foreach ($name in @("MyApp.exe", "My App.lnk")) { Set-Content -LiteralPath (Join-Path $script:folder $name) -Value "x" }
    $script:command = '"{0}" "%1"' -f $script:launcher
    $script:values = @{
      "HKEY_CURRENT_USER\Software\Classes\myapp\shell\open\command" = $script:command
      "HKEY_CURRENT_USER\Software\Classes\Applications\MyApp.exe\shell\open\command" = $script:command
    }
    Mock Get-GpMsiRegistryValue { $script:values[$Key] }
    Mock Get-GpMsiProgramsFolder { $script:folder }
    $script:config = [pscustomobject]@{
      InstallScope = "perUser"; ShortcutName = "My App"; LauncherFileName = "MyApp.exe"; PackageName = "MyApp"
      ProductName = "My App"; Manufacturer = "Example"; Summary = ""
      UrlSchemes = @([pscustomobject]@{ Scheme = "myapp"; Description = "" })
      FileAssociations = @(@{ kind = "extension"; value = ".my"; description = "" })
    }
  }

  AfterEach {
    Remove-Item -Recurse -Force -LiteralPath $script:folder -ErrorAction SilentlyContinue
  }

  It "finds the shortcut, the links and the file types, and sees that they are gone" {
    $registration = Get-GpMsiInstalledRegistration -Config $script:config
    $registration.Missing | Should -HaveCount 0
    $registration.Found | Should -HaveCount 3
    @(Get-GpMsiLeftoverRegistration -Found $registration.Found) | Should -HaveCount 3

    # Another app took the links over: that command isn't ours to have removed.
    $script:values = @{ "HKEY_CURRENT_USER\Software\Classes\myapp\shell\open\command" = '"C:\Other\other.exe" "%1"' }
    Remove-Item -LiteralPath (Join-Path $script:folder "My App.lnk")
    @(Get-GpMsiLeftoverRegistration -Found $registration.Found) | Should -HaveCount 0
  }

  It "names what is missing or starts something else" {
    Remove-Item -LiteralPath (Join-Path $script:folder "My App.lnk")
    $script:values["HKEY_CURRENT_USER\Software\Classes\myapp\shell\open\command"] = '"C:\Gone\MyApp.exe" "%1"'
    $script:values.Remove("HKEY_CURRENT_USER\Software\Classes\Applications\MyApp.exe\shell\open\command")
    $registration = Get-GpMsiInstalledRegistration -Config $script:config
    $registration.Found | Should -HaveCount 0
    [string]::Join("|", $registration.Missing) | Should -BeLike "the Start menu shortcut*|links of myapp:*Gone*|the Open with entry*"
  }

  It "asks only for the shortcut of an app with no links or file types, and for a machine-wide one in HKLM" {
    $script:config.UrlSchemes = @()
    $script:config.FileAssociations = @()
    $registration = Get-GpMsiInstalledRegistration -Config $script:config
    $registration.Missing | Should -HaveCount 0
    $registration.Found | Should -HaveCount 1

    $script:config.InstallScope = "perMachine"
    $script:config.UrlSchemes = @([pscustomobject]@{ Scheme = "myapp"; Description = "" })
    (Get-GpMsiInstalledRegistration -Config $script:config).Missing | Should -BeLike "links of myapp: (HKEY_LOCAL_MACHINE*"
  }
}
