Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Runs a real gp-update-helper. Set GP_UPDATE_HELPER_PATH to a built helper
# (on Windows, with the GNUstep runtime DLLs reachable on Path). Otherwise,
# off Windows, the test builds a copy of updater/objc under dist/ when
# gnustep-config and make are available, and is skipped when they are not.
# On Windows the helper has to be built in an MSYS2 CLANG64 shell, so there
# the test runs only with GP_UPDATE_HELPER_PATH.
#
# The install-outcome cases also build tests/fixtures/updater/apply-outcome-probe.m
# against GPUpdaterCore, and run only off Windows, where the helper finds a
# stand-in msiexec on PATH and writes apply-appimage.sh.
Describe "Updater helper runtime" {
  BeforeAll {
    function Assert-GpEqual {
      param(
        [object]$Actual,
        [object]$Expected,
        [string]$Message
      )

      if ($Actual -ne $Expected) {
        throw "$Message Expected: $Expected Actual: $Actual"
      }
    }

    function Assert-GpTrue {
      param(
        [bool]$Condition,
        [string]$Message
      )

      if (-not $Condition) {
        throw $Message
      }
    }

    function Assert-GpMatch {
      param(
        [string]$Actual,
        [string]$Pattern,
        [string]$Message
      )

      if ($Actual -notmatch $Pattern) {
        throw "$Message Pattern: $Pattern Actual: $Actual"
      }
    }

    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\\.."))
    . (Join-Path $script:repoRoot "scripts\\lib\\core.ps1")

    function Get-GpTestBuildRoot {
      if ($IsWindows) {
        return $null
      }

      if (-not (Get-Command gnustep-config -ErrorAction SilentlyContinue) -or -not (Get-Command make -ErrorAction SilentlyContinue)) {
        return $null
      }

      $buildRoot = Join-Path $script:repoRoot "dist/test-updater-helper"
      if (Test-Path $buildRoot) {
        Remove-Item -Recurse -Force $buildRoot
      }
      Ensure-GpDirectory -Path $buildRoot | Out-Null
      Copy-Item -Recurse -Path (Join-Path $script:repoRoot "updater/objc") -Destination $buildRoot

      $output = & make -C (Join-Path $buildRoot "objc/gp-update-helper") 2>&1
      if ($LASTEXITCODE -ne 0) {
        throw "gp-update-helper did not build:`n$($output -join "`n")"
      }

      return $buildRoot
    }

    function Get-GpTestHelperPath {
      if (-not [string]::IsNullOrWhiteSpace($env:GP_UPDATE_HELPER_PATH)) {
        return $env:GP_UPDATE_HELPER_PATH
      }

      if ($null -eq $script:buildRoot) {
        return $null
      }

      $helperDirectory = Join-Path $script:buildRoot "objc/gp-update-helper"
      foreach ($name in @("gp-update-helper.exe", "gp-update-helper")) {
        $candidate = Join-Path $helperDirectory $name
        if (Test-Path $candidate) {
          return $candidate
        }
      }

      throw "gp-update-helper was built but not found in $helperDirectory"
    }

    function Get-GpTestProbePath {
      if ($null -eq $script:buildRoot) {
        return $null
      }

      $coreDirectory = Join-Path $script:buildRoot "objc/GPUpdaterCore"
      $probePath = Join-Path $script:buildRoot "apply-outcome-probe"
      $objcFlags = @((& gnustep-config --objc-flags) -split '\s+' | Where-Object { $_ })
      $baseLibs = @((& gnustep-config --base-libs) -split '\s+' | Where-Object { $_ })
      $arguments = @($objcFlags) + @(
        "-I", (Join-Path $coreDirectory "Headers"),
        "-o", $probePath,
        (Join-Path $script:repoRoot "tests/fixtures/updater/apply-outcome-probe.m"),
        (Join-Path $coreDirectory "libGPUpdaterCore.a")
      ) + @($baseLibs)
      $output = & clang @arguments 2>&1
      if ($LASTEXITCODE -ne 0) {
        throw "apply-outcome-probe did not build:`n$($output -join "`n")"
      }

      return $probePath
    }

    # GNUstep's libraries need not be on the default search path.
    function Get-GpTestLibraryPath {
      if ($IsWindows -or -not (Get-Command gnustep-config -ErrorAction SilentlyContinue)) {
        return $null
      }

      $libraryDirectories = @(
        foreach ($variable in @("GNUSTEP_USER_LIBRARIES", "GNUSTEP_LOCAL_LIBRARIES", "GNUSTEP_SYSTEM_LIBRARIES")) {
          & gnustep-config "--variable=$variable"
        }
      ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
      # libgnustep-base needs libdispatch, which a managed install may keep
      # elsewhere under its root (gnustep-config is in <root>/System/Tools).
      $gnustepRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Get-Command gnustep-config).Source))
      $libraryDirectories += @(
        Get-ChildItem -Path $gnustepRoot -Recurse -Filter "libdispatch.so*" -ErrorAction SilentlyContinue |
          ForEach-Object { $_.DirectoryName } |
          Select-Object -Unique
      )
      if (-not [string]::IsNullOrWhiteSpace($env:LD_LIBRARY_PATH)) {
        $libraryDirectories += $env:LD_LIBRARY_PATH
      }
      return ($libraryDirectories -join ":")
    }

    # Runs a tool to completion and returns its exit code and standard output.
    function Invoke-GpTestTool {
      param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,
        [string[]]$ArgumentList = @(),
        [string]$WorkingDirectory,
        [hashtable]$Environment = @{},
        [switch]$WindowsPathSpelling
      )

      $startInfo = [System.Diagnostics.ProcessStartInfo]::new($FilePath)
      foreach ($argument in $ArgumentList) {
        $startInfo.ArgumentList.Add($argument)
      }
      $startInfo.UseShellExecute = $false
      $startInfo.RedirectStandardOutput = $true
      if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) {
        $startInfo.WorkingDirectory = $WorkingDirectory
      }
      if ($IsWindows -and $WindowsPathSpelling) {
        # A process the MSI launcher starts sees "Path", not "PATH".
        $pathValue = $startInfo.Environment["PATH"]
        $startInfo.Environment.Remove("PATH") | Out-Null
        $startInfo.Environment.Add("Path", $pathValue)
      }
      if ($null -ne $script:libraryPath) {
        $startInfo.Environment["LD_LIBRARY_PATH"] = $script:libraryPath
      }
      foreach ($name in $Environment.Keys) {
        $startInfo.Environment[$name] = [string]$Environment[$name]
      }

      $process = [System.Diagnostics.Process]::Start($startInfo)
      $outputTask = $process.StandardOutput.ReadToEndAsync()
      if (-not $process.WaitForExit(120000)) {
        $process.Kill()
        throw "$FilePath did not finish within two minutes."
      }
      $process.WaitForExit()

      return [pscustomobject]@{
        ExitCode = $process.ExitCode
        Output = $outputTask.Result.Trim()
      }
    }

    function Get-GpTestOutcome {
      param(
        [Parameter(Mandatory = $true)]
        [string]$Directory
      )

      $result = Invoke-GpTestTool -FilePath $script:probePath -ArgumentList @("outcome", $Directory)
      if ($result.ExitCode -ne 0) {
        throw "apply-outcome-probe outcome exited with $($result.ExitCode)"
      }
      if ($result.Output -eq "null") {
        return $null
      }
      return ($result.Output | ConvertFrom-Json -AsHashtable)
    }

    function New-GpTestRoot {
      $root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-helper-test-" + [guid]::NewGuid().ToString("N"))
      Ensure-GpDirectory -Path $root | Out-Null
      return $root
    }

    function Get-GpTestStateError {
      param([System.Collections.IDictionary]$State)

      if ($State.Contains("error")) {
        return $State["error"]["message"]
      }
      return ""
    }

    $script:buildRoot = Get-GpTestBuildRoot
    # The published test key (docs/update-feed-contract.md, "Test vector"): its
    # seed is the 32 ASCII bytes "gnustep-packager test key, never". Validation
    # refuses it as an app's updates.publicEDKey. edSignature values sign the
    # payload strings; versionSignature values sign the canonical message for
    # com.example.MyGNUstepApp with the version, channel and platform named
    # (windows-x64 for the installers, linux-x64 for the AppImage).
    $script:testPublicEDKey = "Ll6BcPIwCiJWeu8fUhAG52rU62luKpZdTNsdJBfgxIs="
    $script:msiPayload = "not really an installer"
    $script:msiEdSignature = "OontQOUseqhwI8bs9WutMZpDP8CsAJ7VAmIO0CC3B40C29NAXAk7mHaLJVtbDOQxK+tUxuneXomb1b8VAoQ7Bw=="
    $script:msiVersionSignature = "OznddanxdN2fuBl7/hJlwqj+rFthQ+ItcaDcH25RKtjymCuDudMpn+23Ynocc+6d8im05LYjMhCWnaGyK39+BA=="
    $script:msiArm64VersionSignature = "2/pWnAvBIQYEr9lOxCNtmRyH9M4UD6BfFj6K3nwPXPCOY4QEFwprlDNPUoc/kdysYe7CwxZWsCoWTpwlLCKpDg=="
    $script:msiBetaVersionSignature = "na8eZrDRfQDf71hUzIzBgx0gOjqvtHAFZDBygD8JVKHVJrccKR8qCrsnG/2Kp3jC4mfMyJ20IGO8nRi7P+z/DA=="
    $script:appImagePayload = "not really an AppImage"
    $script:appImageEdSignature = "xVwngNmacGV+JzBgtD6p5yPZDKpP0Zzp0fNjld0zH5mI+yD9rbWFk4vpb2oL/YSEOsM2LRoGO5fqQUBJpPkiCQ=="
    $script:appImageVersionSignature = "mn/JSwKs5F0JsC7gKXM/r79HOKGmC8Ppa/C1EnnrfK+M4Xjgyqlk3vrenmUZAky6/C37HV0zKPF62OOlB956Bg=="
    # A genuinely signed older release (1.2.1) and the installed one (1.2.2).
    $script:olderPayload = "an older installer"
    $script:olderEdSignature = "Sy88eRhNkHiN6wWkcsjwm673DHg9YPLFOQf+/W9xlQoPPZ3hoVD8GRoDeD3tqDUQtR6WO7o2q0QRtexoX9HOCw=="
    $script:olderVersionSignature = "45AqH9kY/tfKrycQeZr8HEo4yWq71s7pqvTQgorem2IKmFNiRu6NC7wnXaxaqPfw5kFwysK9DqIXNM80AeQdDA=="
    $script:installedPayload = "the installed installer"
    $script:installedEdSignature = "jt7bX6Ugp0CiEHgECdT2BRdie5/Wi4HX9rnM5KQH8yuxC02A4HUat3Bu4Xul3mvxpft4Hnr6fK7EOuWLdm9NDA=="
    $script:installedVersionSignature = "WPnt33rw95HCZduZ/hjD3/U5Zff/eUUxRxgjHVpPDW8dOtsm1Az/Z+uL0VASjeK1hjCKNEKSzo8KcvKVUOurBw=="

    # Runs the prepare phase on an MSI plan with the given key and signature,
    # and returns the state the helper wrote and its exit code.
    function Invoke-GpTestPrepare {
      param(
        [string]$PublicEDKey,
        [string]$EdSignature,
        [string]$Payload = $script:msiPayload,
        [string]$VersionSignature = $script:msiVersionSignature,
        [string]$ReleaseVersion = "1.2.3",
        [string]$CurrentVersion = "1.2.2",
        [string]$Channel = "stable",
        [string]$Platform = "windows-x64",
        [string]$AssetName = "MyGNUstepApp-1.2.3.msi",
        [string]$FeedSha256,
        [string]$WorkingFolder = "work",
        [string]$StateFolder = "state"
      )

      $root = New-GpTestRoot
      try {
        $workingRoot = Join-Path $root $WorkingFolder
        Ensure-GpDirectory -Path $workingRoot | Out-Null
        $assetPath = Join-Path $root "MyGNUstepApp-1.2.3.msi"
        [System.IO.File]::WriteAllText($assetPath, $Payload)
        $package = [ordered]@{ id = "com.example.MyGNUstepApp"; name = "MyGNUstepApp"; displayName = "My GNUstep App"; currentVersion = $CurrentVersion; backend = "msi"; channel = $Channel }
        if ($PublicEDKey) { $package["publicEDKey"] = $PublicEDKey }
        $asset = [ordered]@{
          backend = "msi"
          platform = $Platform
          kind = "msi"
          name = $AssetName
          url = ([System.Uri]::new($assetPath)).AbsoluteUri
          sha256 = $(if ($FeedSha256) { $FeedSha256 } else { (Get-FileHash -Algorithm SHA256 -Path $assetPath).Hash.ToLowerInvariant() })
        }
        if ($EdSignature) { $asset["edSignature"] = $EdSignature }
        if ($VersionSignature) { $asset["versionSignature"] = $VersionSignature }
        $stateRoot = Ensure-GpDirectory -Path (Join-Path $root $StateFolder)
        $planPath = Join-Path $stateRoot "plan.json"
        $statePath = Join-Path $stateRoot "update-state.json"
        [System.IO.File]::WriteAllText($planPath, ([ordered]@{
          formatVersion = 1
          package = $package
          release = [ordered]@{ version = $ReleaseVersion }
          asset = $asset
          execution = [ordered]@{ stateFile = $statePath; workingRoot = $workingRoot }
        } | ConvertTo-Json -Depth 8))
        $result = Invoke-GpTestTool -FilePath $script:helperPath -ArgumentList @("--mode", "prepare", "--plan", $planPath, "--state-file", $statePath)
        return [pscustomobject]@{ State = (Get-GpJsonFile -Path $statePath); ExitCode = $result.ExitCode; Downloaded = (@(Get-ChildItem -Path $workingRoot -Recurse -File -ErrorAction SilentlyContinue).Count -gt 0) }
      } finally {
        Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
      }
    }

    $script:helperPath = Get-GpTestHelperPath
    $script:probePath = Get-GpTestProbePath
    # On Windows and macOS the workflow builds the probe only for the tests of
    # windows that share a state directory.
    $script:ownerProbePath = if ($env:GP_UPDATE_OWNER_PROBE_PATH) { $env:GP_UPDATE_OWNER_PROBE_PATH } else { $script:probePath }
    $script:libraryPath = Get-GpTestLibraryPath
  }

  It "verifies a download when run outside the system directory with Windows' Path spelling" {
    if ($null -eq $script:helperPath) {
      Set-ItResult -Skipped -Because "GP_UPDATE_HELPER_PATH is not set and the helper can't be built here"
      return
    }

    $root = New-GpTestRoot
    $workingDirectory = Join-Path $root "cwd"
    $workingRoot = Join-Path $root "work"
    Ensure-GpDirectory -Path $workingDirectory | Out-Null
    Ensure-GpDirectory -Path $workingRoot | Out-Null

    try {
      $assetPath = Join-Path $root "MyGNUstepApp-1.2.3.msi"
      [System.IO.File]::WriteAllText($assetPath, $script:msiPayload)
      $sha256 = (Get-FileHash -Algorithm SHA256 -Path $assetPath).Hash.ToLowerInvariant()

      $planPath = Join-Path $root "plan.json"
      $statePath = Join-Path $root "update-state.json"
      $plan = [ordered]@{
        formatVersion = 1
        package = [ordered]@{
          id = "com.example.MyGNUstepApp"
          name = "MyGNUstepApp"
          displayName = "My GNUstep App"
          currentVersion = "1.2.2"
          backend = "msi"
          channel = "stable"
          publicEDKey = $script:testPublicEDKey
        }
        release = [ordered]@{ version = "1.2.3" }
        asset = [ordered]@{
          backend = "msi"
          platform = "windows-x64"
          kind = "msi"
          name = "MyGNUstepApp-1.2.3.msi"
          url = ([System.Uri]::new($assetPath)).AbsoluteUri
          sha256 = $sha256
          edSignature = $script:msiEdSignature
          versionSignature = $script:msiVersionSignature
        }
        execution = [ordered]@{
          stateFile = $statePath
          workingRoot = $workingRoot
        }
      }
      [System.IO.File]::WriteAllText($planPath, ($plan | ConvertTo-Json -Depth 8))

      $result = Invoke-GpTestTool -FilePath $script:helperPath -ArgumentList @("--mode", "prepare", "--plan", $planPath, "--state-file", $statePath) -WorkingDirectory $workingDirectory -WindowsPathSpelling

      $state = Get-GpJsonFile -Path $statePath
      if ($state["status"] -ne "readyToApply") {
        throw "Expected readyToApply, got $($state["status"]): $($state["message"]) $(Get-GpTestStateError -State $state)"
      }
      if ($state["apply"]["mode"] -ne "msi-install") {
        throw "Expected the msi-install apply mode, got $($state["apply"]["mode"])"
      }
      if ($result.ExitCode -ne 0) {
        throw "gp-update-helper exited with $($result.ExitCode)"
      }
    } finally {
      Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
  }

  It "refuses an update when the app has no signing key" {
    if ($null -eq $script:helperPath) {
      Set-ItResult -Skipped -Because "GP_UPDATE_HELPER_PATH is not set and the helper can't be built here"
      return
    }

    $result = Invoke-GpTestPrepare -PublicEDKey $null -EdSignature $script:msiEdSignature
    Assert-GpEqual -Actual $result.State["status"] -Expected "failed" -Message "With no public key the helper must refuse the update."
    Assert-GpMatch -Actual (Get-GpTestStateError -State $result.State) -Pattern "signing key" -Message "The refusal should name the missing key."
    Assert-GpTrue -Condition (-not $result.Downloaded) -Message "The helper should refuse before downloading."
    Assert-GpTrue -Condition ($result.ExitCode -ne 0) -Message "The helper should exit with an error."
  }

  It "refuses an update whose feed entry has no signature" {
    if ($null -eq $script:helperPath) {
      Set-ItResult -Skipped -Because "GP_UPDATE_HELPER_PATH is not set and the helper can't be built here"
      return
    }

    $result = Invoke-GpTestPrepare -PublicEDKey $script:testPublicEDKey -EdSignature $null
    Assert-GpEqual -Actual $result.State["status"] -Expected "failed" -Message "With no signature the helper must refuse the update."
    Assert-GpMatch -Actual (Get-GpTestStateError -State $result.State) -Pattern "not signed" -Message "The refusal should say the update isn't signed."
  }

  It "refuses and deletes a download whose signature doesn't match" {
    if ($null -eq $script:helperPath) {
      Set-ItResult -Skipped -Because "GP_UPDATE_HELPER_PATH is not set and the helper can't be built here"
      return
    }

    $result = Invoke-GpTestPrepare -PublicEDKey $script:testPublicEDKey -EdSignature $script:msiEdSignature -Payload "a tampered installer"
    Assert-GpEqual -Actual $result.State["status"] -Expected "failed" -Message "A wrong signature must be refused."
    Assert-GpMatch -Actual (Get-GpTestStateError -State $result.State) -Pattern "does not match" -Message "The refusal should say the signature doesn't match."
    Assert-GpTrue -Condition (-not $result.Downloaded) -Message "The refused download should be deleted."
  }

  It "refuses and deletes a download whose SHA-256 isn't the signed one" {
    if ($null -eq $script:helperPath) {
      Set-ItResult -Skipped -Because "GP_UPDATE_HELPER_PATH is not set and the helper can't be built here"
      return
    }

    $sha = [System.Security.Cryptography.SHA256]::Create()
    $signedSha256 = [System.Convert]::ToHexString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($script:msiPayload))).ToLowerInvariant()
    $result = Invoke-GpTestPrepare -PublicEDKey $script:testPublicEDKey -EdSignature $script:msiEdSignature -Payload "another file" -FeedSha256 $signedSha256
    Assert-GpEqual -Actual $result.State["status"] -Expected "failed" -Message "Another file must be refused."
    Assert-GpEqual -Actual $result.State["message"] -Expected "Downloaded update failed verification." -Message "It should get as far as checking the download."
    Assert-GpTrue -Condition (-not $result.Downloaded) -Message "The refused download should be deleted."
  }

  It "refuses an asset name that isn't a plain file name: <Name>" -TestCases @(
    @{ Name = "folder/app.msi" }, @{ Name = "folder\app.msi" }, @{ Name = "app.msi:stream" }, @{ Name = ".." }, @{ Name = "nul.msi" }, @{ Name = "app.msi." }
  ) {
    param([string]$Name)
    if ($null -eq $script:helperPath) {
      Set-ItResult -Skipped -Because "GP_UPDATE_HELPER_PATH is not set and the helper can't be built here"
      return
    }

    $result = Invoke-GpTestPrepare -PublicEDKey $script:testPublicEDKey -EdSignature $script:msiEdSignature -AssetName $Name
    Assert-GpEqual -Actual $result.State["status"] -Expected "failed" -Message "The name must be refused."
    Assert-GpMatch -Actual (Get-GpTestStateError -State $result.State) -Pattern "file name is not valid" -Message "The refusal should name the file name."
    Assert-GpTrue -Condition (-not $result.Downloaded) -Message "The helper should refuse before downloading."
  }

  It "accepts a newer release whose version signature matches" {
    if ($null -eq $script:helperPath) {
      Set-ItResult -Skipped -Because "GP_UPDATE_HELPER_PATH is not set and the helper can't be built here"
      return
    }

    $result = Invoke-GpTestPrepare -PublicEDKey $script:testPublicEDKey -EdSignature $script:msiEdSignature
    Assert-GpEqual -Actual $result.State["status"] -Expected "readyToApply" -Message "A correctly signed newer release should be prepared ($(Get-GpTestStateError -State $result.State))."
    Assert-GpMatch -Actual $result.State["downloadedPath"] -Pattern "[\\/]downloads[\\/][^\\/]+[\\/]update\.msi$" -Message "The download should be in a folder of its own, under the helper's name."
  }

  # certutil prints the path in Windows' ANSI code page, which isn't UTF-8.
  It "verifies a download in a folder with a non-ASCII name" {
    if ($null -eq $script:helperPath) {
      Set-ItResult -Skipped -Because "GP_UPDATE_HELPER_PATH is not set and the helper can't be built here"
      return
    }

    $result = Invoke-GpTestPrepare -PublicEDKey $script:testPublicEDKey -EdSignature $script:msiEdSignature -WorkingFolder ("J" + [char]0x00FC + "rgen")
    Assert-GpEqual -Actual $result.State["status"] -Expected "readyToApply" -Message "The download should be hashed and prepared ($(Get-GpTestStateError -State $result.State))."
  }

  It "says so when the download's path is too long for Windows" -Skip:(-not $IsWindows) {
    if ($null -eq $script:helperPath) {
      Set-ItResult -Skipped -Because "GP_UPDATE_HELPER_PATH is not set and the helper can't be built here"
      return
    }

    $result = Invoke-GpTestPrepare -PublicEDKey $script:testPublicEDKey -EdSignature $script:msiEdSignature -WorkingFolder ("a" * 240)
    $result.State["status"] | Should -Not -Be "readyToApply"
    Get-GpTestStateError -State $result.State | Should -Match "too long a path for Windows: [^/]+$"
  }

  # Windows gives main() its arguments in the ANSI code page. That has the
  # first folder's letters, in other bytes than UTF-8, but not the second's.
  It "reads its plan and writes its state in a folder with a non-ASCII name: <Name>" -TestCases @(
    @{ Name = "Jos" + [char]0x00E9 }
    @{ Name = "Jos" + [char]0x00E9 + " " + [char]0x6E2C + [char]0x8A66 }
  ) {
    param($Name)
    if ($null -eq $script:helperPath) {
      Set-ItResult -Skipped -Because "GP_UPDATE_HELPER_PATH is not set and the helper can't be built here"
      return
    }

    $result = Invoke-GpTestPrepare -PublicEDKey $script:testPublicEDKey -EdSignature $script:msiEdSignature -StateFolder $Name
    Assert-GpEqual -Actual $result.State["status"] -Expected "readyToApply" -Message "The helper should prepare the update ($(Get-GpTestStateError -State $result.State))."
  }

  It "refuses a validly signed older payload offered as a newer version (rollback)" {
    if ($null -eq $script:helperPath) {
      Set-ItResult -Skipped -Because "GP_UPDATE_HELPER_PATH is not set and the helper can't be built here"
      return
    }

    # The feed claims 1.2.3 but serves the publisher's real, signed 1.2.1.
    $result = Invoke-GpTestPrepare -PublicEDKey $script:testPublicEDKey -Payload $script:olderPayload -EdSignature $script:olderEdSignature -VersionSignature $script:olderVersionSignature -ReleaseVersion "1.2.3"
    Assert-GpEqual -Actual $result.State["status"] -Expected "failed" -Message "A signed older payload under a newer version must be refused."
    Assert-GpMatch -Actual (Get-GpTestStateError -State $result.State) -Pattern "version signature does not match" -Message "The refusal should name the version signature."
    Assert-GpTrue -Condition (-not $result.Downloaded) -Message "The helper should refuse before downloading."
  }

  It "refuses a metadata-only version bump of the installed payload" {
    if ($null -eq $script:helperPath) {
      Set-ItResult -Skipped -Because "GP_UPDATE_HELPER_PATH is not set and the helper can't be built here"
      return
    }

    $result = Invoke-GpTestPrepare -PublicEDKey $script:testPublicEDKey -Payload $script:installedPayload -EdSignature $script:installedEdSignature -VersionSignature $script:installedVersionSignature -ReleaseVersion "1.2.3"
    Assert-GpEqual -Actual $result.State["status"] -Expected "failed" -Message "The installed payload relabelled as 1.2.3 must be refused."
    Assert-GpMatch -Actual (Get-GpTestStateError -State $result.State) -Pattern "version signature does not match" -Message "The refusal should name the version signature."
  }

  It "refuses a correctly signed release that is not newer than the installed version" {
    if ($null -eq $script:helperPath) {
      Set-ItResult -Skipped -Because "GP_UPDATE_HELPER_PATH is not set and the helper can't be built here"
      return
    }

    # The publisher's real 1.2.1 entry, replayed to an app at 1.2.2.
    $older = Invoke-GpTestPrepare -PublicEDKey $script:testPublicEDKey -Payload $script:olderPayload -EdSignature $script:olderEdSignature -VersionSignature $script:olderVersionSignature -ReleaseVersion "1.2.1"
    Assert-GpEqual -Actual $older.State["status"] -Expected "failed" -Message "An older release must be refused."
    Assert-GpMatch -Actual (Get-GpTestStateError -State $older.State) -Pattern "not newer than the installed version \(1\.2\.2\)" -Message "The refusal should say it isn't newer."

    $same = Invoke-GpTestPrepare -PublicEDKey $script:testPublicEDKey -Payload $script:installedPayload -EdSignature $script:installedEdSignature -VersionSignature $script:installedVersionSignature -ReleaseVersion "1.2.2"
    Assert-GpEqual -Actual $same.State["status"] -Expected "failed" -Message "The installed version must not be reinstalled as an update."
  }

  It "refuses a release signed for another channel" {
    if ($null -eq $script:helperPath) {
      Set-ItResult -Skipped -Because "GP_UPDATE_HELPER_PATH is not set and the helper can't be built here"
      return
    }

    $result = Invoke-GpTestPrepare -PublicEDKey $script:testPublicEDKey -EdSignature $script:msiEdSignature -VersionSignature $script:msiBetaVersionSignature -Channel "stable"
    Assert-GpEqual -Actual $result.State["status"] -Expected "failed" -Message "A beta-signed release must not install on stable."
    Assert-GpMatch -Actual (Get-GpTestStateError -State $result.State) -Pattern "version signature does not match" -Message "The refusal should name the version signature."
  }

  It "refuses a release signed for another platform" {
    if ($null -eq $script:helperPath) {
      Set-ItResult -Skipped -Because "GP_UPDATE_HELPER_PATH is not set and the helper can't be built here"
      return
    }

    # A genuine windows-x64 installer relabelled as windows-arm64, and the reverse.
    $relabelled = Invoke-GpTestPrepare -PublicEDKey $script:testPublicEDKey -EdSignature $script:msiEdSignature -Platform "windows-arm64"
    Assert-GpEqual -Actual $relabelled.State["status"] -Expected "failed" -Message "An x64 file labelled arm64 must be refused."
    Assert-GpMatch -Actual (Get-GpTestStateError -State $relabelled.State) -Pattern "version signature does not match" -Message "The refusal should name the version signature."

    $armSigned = Invoke-GpTestPrepare -PublicEDKey $script:testPublicEDKey -EdSignature $script:msiEdSignature -VersionSignature $script:msiArm64VersionSignature -Platform "windows-x64"
    Assert-GpEqual -Actual $armSigned.State["status"] -Expected "failed" -Message "A file signed as arm64 must not install as x64."

    $noPlatform = Invoke-GpTestPrepare -PublicEDKey $script:testPublicEDKey -EdSignature $script:msiEdSignature -Platform ""
    Assert-GpEqual -Actual $noPlatform.State["status"] -Expected "failed" -Message "A plan with no platform can't be checked and must be refused."
  }

  It "refuses a release whose version signature is missing or altered" {
    if ($null -eq $script:helperPath) {
      Set-ItResult -Skipped -Because "GP_UPDATE_HELPER_PATH is not set and the helper can't be built here"
      return
    }

    $missing = Invoke-GpTestPrepare -PublicEDKey $script:testPublicEDKey -EdSignature $script:msiEdSignature -VersionSignature ""
    Assert-GpEqual -Actual $missing.State["status"] -Expected "failed" -Message "A release without a version signature must be refused."
    Assert-GpMatch -Actual (Get-GpTestStateError -State $missing.State) -Pattern "version is not signed" -Message "The refusal should say the version isn't signed."

    $bytes = [System.Convert]::FromBase64String($script:msiVersionSignature)
    $bytes[10] = $bytes[10] -bxor 0x01
    $altered = Invoke-GpTestPrepare -PublicEDKey $script:testPublicEDKey -EdSignature $script:msiEdSignature -VersionSignature ([System.Convert]::ToBase64String($bytes))
    Assert-GpEqual -Actual $altered.State["status"] -Expected "failed" -Message "An altered version signature must be refused."
    Assert-GpMatch -Actual (Get-GpTestStateError -State $altered.State) -Pattern "version signature does not match" -Message "The refusal should name the version signature."
  }

  It "reports a failed MSI install, with msiexec's exit code, at the next launch" {
    if ($null -eq $script:helperPath -or $null -eq $script:probePath) {
      Set-ItResult -Skipped -Because "it needs the helper and GPUpdaterCore built here, which happens only off Windows"
      return
    }

    $root = New-GpTestRoot
    try {
      # A stand-in msiexec that fails. Exit codes off Windows have 8 bits,
      # so it can't return 1625 itself; the next test covers that code.
      $toolDirectory = Ensure-GpDirectory -Path (Join-Path $root "tools")
      $msiexecPath = Join-Path $toolDirectory "msiexec"
      [System.IO.File]::WriteAllText($msiexecPath, "#!/bin/sh`nexit 89`n")
      # Stands in for the installed app, and records the state it starts with.
      $appPath = Join-Path $toolDirectory "app"
      $startedPath = Join-Path $root "started.json"
      [System.IO.File]::WriteAllText($appPath, "#!/bin/sh`ncat '$root/update-state.json' >>'$startedPath.tmp'`nmv '$startedPath.tmp' '$startedPath'`n")
      & chmod +x $msiexecPath $appPath

      $packagePath = Join-Path $root "MyGNUstepApp-1.2.3.msi"
      [System.IO.File]::WriteAllText($packagePath, "not really an installer")
      $planPath = Join-Path $root "update-plan.json"
      $statePath = Join-Path $root "update-state.json"
      [System.IO.File]::WriteAllText($planPath, ([ordered]@{
        formatVersion = 1
        execution = [ordered]@{ stateFile = $statePath; workingRoot = $root; relaunchExecutablePath = $appPath }
      } | ConvertTo-Json -Depth 8))
      [System.IO.File]::WriteAllText($statePath, ([ordered]@{
        formatVersion = 1
        status = "readyToApply"
        downloadedPath = $packagePath
        apply = [ordered]@{ mode = "msi-install" }
      } | ConvertTo-Json -Depth 8))

      # What the app records as it quits to install.
      $downloadUrl = "https://example.invalid/releases/MyGNUstepApp-1.2.3.msi"
      $record = Invoke-GpTestTool -FilePath $script:probePath -ArgumentList @("record", $root, "1.2.3", "msi", $downloadUrl)
      Assert-GpEqual -Actual $record.ExitCode -Expected 0 -Message "The install request should be recorded."
      $pending = Get-GpTestOutcome -Directory $root
      Assert-GpTrue -Condition ($null -ne $pending -and -not [bool]$pending["failed"]) -Message "Before the install runs, the update is only ready to apply, not failed."

      $apply = Invoke-GpTestTool -FilePath $script:helperPath -ArgumentList @("--mode", "apply", "--plan", $planPath, "--state-file", $statePath) -Environment @{
        PATH = "${toolDirectory}:$env:PATH"
      }
      Assert-GpEqual -Actual $apply.ExitCode -Expected 1 -Message "The helper should fail when msiexec does."
      $state = Get-GpJsonFile -Path $statePath
      Assert-GpEqual -Actual $state["status"] -Expected "failed" -Message "The state should record the failed install."
      Assert-GpEqual -Actual $state["error"]["exitCode"] -Expected 89 -Message "The state should keep msiexec's exit code as a number."
      for ($wait = 0; $wait -lt 100 -and -not (Test-Path $startedPath); $wait++) { Start-Sleep -Milliseconds 100 }
      Assert-GpTrue -Condition (Test-Path $startedPath) -Message "The version still installed should be started again."
      # One JSON object: it was started once, after the state was written.
      Assert-GpEqual -Actual (Get-GpJsonFile -Path $startedPath)["status"] -Expected "failed" -Message "The app should start after the failure is recorded."

      $outcome = Get-GpTestOutcome -Directory $root
      Assert-GpTrue -Condition ($null -ne $outcome) -Message "The next launch should find the failed install."
      Assert-GpTrue -Condition ([bool]$outcome["failed"]) -Message "The outcome should be a failure."
      Assert-GpEqual -Actual $outcome["installerExitCode"] -Expected 89 -Message "The outcome should carry msiexec's exit code."
      Assert-GpMatch -Actual $outcome["failureReason"] -Pattern "Windows Installer reported error 89" -Message "An unlisted code should still be named."
      Assert-GpEqual -Actual $outcome["downloadUrl"] -Expected $downloadUrl -Message "The outcome should offer the installer's download."
      Assert-GpEqual -Actual $outcome["version"] -Expected "1.2.3" -Message "The outcome should name the version that wasn't installed."

      Invoke-GpTestTool -FilePath $script:probePath -ArgumentList @("clear", $root) | Out-Null
      Assert-GpTrue -Condition ($null -eq (Get-GpTestOutcome -Directory $root)) -Message "Once shown, the failure should not be reported again."
      foreach ($name in @("apply-request.json", "update-state.json", "update-plan.json")) {
        Assert-GpTrue -Condition (-not (Test-Path (Join-Path $root $name))) -Message "Clearing should remove $name."
      }
    } finally {
      Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
  }

  It "reports an MSI install refused by policy, as apply-msi.cmd records it, in plain words" {
    if ($null -eq $script:probePath) {
      Set-ItResult -Skipped -Because "it needs GPUpdaterCore built here, which happens only off Windows"
      return
    }

    # The line apply-msi.cmd writes for a failed install, taken from the
    # helper's source, with cmd's %CODE% as msiexec returns it under
    # DisableMsi (Windows Server's default).
    $helperSource = Get-Content -Raw -Path (Join-Path $script:repoRoot "updater/objc/gp-update-helper/Source/main.m")
    $match = [regex]::Match($helperSource, '"echo (\{\\"formatVersion\\": 1, \\"status\\": \\"failed\\", \\"message\\": \\"MSI installation failed\.\\".*?)>\\"%STATE%\.tmp\\"')
    Assert-GpTrue -Condition $match.Success -Message "apply-msi.cmd's failure line should be in main.m."
    $stateText = $match.Groups[1].Value.Replace('\"', '"').Replace("%CODE%", "1625")

    $root = New-GpTestRoot
    try {
      [System.IO.File]::WriteAllText((Join-Path $root "update-state.json"), $stateText)
      [System.IO.File]::WriteAllText((Join-Path $root "msiexec.log"), "MSI (s) (00:00): Product: refused by policy")
      Invoke-GpTestTool -FilePath $script:probePath -ArgumentList @("record", $root, "1.2.3", "msi", "https://example.invalid/a.msi") | Out-Null

      $outcome = Get-GpTestOutcome -Directory $root
      Assert-GpTrue -Condition ($null -ne $outcome -and [bool]$outcome["failed"]) -Message "apply-msi.cmd's failure should be found. State: $stateText"
      Assert-GpEqual -Actual $outcome["installerExitCode"] -Expected 1625 -Message "The outcome should carry msiexec's exit code."
      Assert-GpMatch -Actual $outcome["failureReason"] -Pattern "turned off on this computer by policy" -Message "1625 should be explained in plain words."
      Assert-GpMatch -Actual $outcome["logPath"] -Pattern "msiexec\.log$" -Message "The outcome should point at msiexec's log."
    } finally {
      Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
  }

  It "reports an AppImage that could not be replaced at the next launch" {
    if ($null -eq $script:helperPath -or $null -eq $script:probePath) {
      Set-ItResult -Skipped -Because "it needs the helper and GPUpdaterCore built here, which happens only off Windows"
      return
    }

    $root = New-GpTestRoot
    try {
      $assetPath = Join-Path $root "MyGNUstepApp-1.2.3-x86_64.AppImage"
      [System.IO.File]::WriteAllText($assetPath, $script:appImagePayload)
      $applications = Ensure-GpDirectory -Path (Join-Path $root "Applications")
      $currentPath = Join-Path $applications "MyGNUstepApp.AppImage"
      [System.IO.File]::WriteAllText($currentPath, "the current AppImage")
      $workingRoot = Ensure-GpDirectory -Path (Join-Path $root "work")
      $planPath = Join-Path $workingRoot "update-plan.json"
      $statePath = Join-Path $workingRoot "update-state.json"
      [System.IO.File]::WriteAllText($planPath, ([ordered]@{
        formatVersion = 1
        package = [ordered]@{ id = "com.example.MyGNUstepApp"; backend = "appimage"; currentVersion = "1.2.2"; channel = "stable"; publicEDKey = $script:testPublicEDKey }
        release = [ordered]@{ version = "1.2.3" }
        asset = [ordered]@{
          backend = "appimage"
          platform = "linux-x64"
          kind = "appimage"
          name = "MyGNUstepApp-1.2.3-x86_64.AppImage"
          url = ([System.Uri]::new($assetPath)).AbsoluteUri
          sha256 = (Get-FileHash -Algorithm SHA256 -Path $assetPath).Hash.ToLowerInvariant()
          edSignature = $script:appImageEdSignature
          versionSignature = $script:appImageVersionSignature
        }
        execution = [ordered]@{
          stateFile = $statePath
          workingRoot = $workingRoot
          linux = [ordered]@{ currentAppImagePath = $currentPath }
        }
      } | ConvertTo-Json -Depth 8))

      $prepare = Invoke-GpTestTool -FilePath $script:helperPath -ArgumentList @("--mode", "prepare", "--plan", $planPath, "--state-file", $statePath) -Environment @{ PATH = "/usr/bin:/bin" }
      $state = Get-GpJsonFile -Path $statePath
      Assert-GpEqual -Actual $state["status"] -Expected "readyToApply" -Message "Prepare should succeed ($($state["message"]) $(Get-GpTestStateError -State $state))."
      Assert-GpEqual -Actual $prepare.ExitCode -Expected 0 -Message "Prepare should exit cleanly."
      $scriptPath = $state["apply"]["script"]
      Assert-GpTrue -Condition (Test-Path $scriptPath) -Message "Prepare should write apply-appimage.sh."

      Invoke-GpTestTool -FilePath $script:probePath -ArgumentList @("record", $workingRoot, "1.2.3", "appimage", "https://example.invalid/MyGNUstepApp-1.2.3-x86_64.AppImage") | Out-Null

      # The AppImage's folder went away after the app quit (an unmounted
      # drive, say), so the new AppImage can't be put next to it.
      Remove-Item -Recurse -Force $applications
      $apply = Invoke-GpTestTool -FilePath "/bin/sh" -ArgumentList @($scriptPath, "")
      Assert-GpEqual -Actual $apply.ExitCode -Expected 1 -Message "The apply script should fail."

      $outcome = Get-GpTestOutcome -Directory $workingRoot
      Assert-GpTrue -Condition ($null -ne $outcome -and [bool]$outcome["failed"]) -Message "The next launch should find the failed AppImage update."
      Assert-GpEqual -Actual $outcome["installerExitCode"] -Expected 0 -Message "An AppImage failure has no installer exit code."
      Assert-GpMatch -Actual $outcome["failureReason"] -Pattern "could not be copied next to the current one" -Message "The reason should be the apply script's own."
      Assert-GpMatch -Actual $outcome["logPath"] -Pattern "apply-appimage\.log$" -Message "The outcome should point at the apply script's log."
    } finally {
      Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
  }

  It "says nothing at launch unless an install the app quit for failed" {
    if ($null -eq $script:probePath) {
      Set-ItResult -Skipped -Because "it needs GPUpdaterCore built here, which happens only off Windows"
      return
    }

    $root = New-GpTestRoot
    try {
      $statePath = Join-Path $root "update-state.json"
      # A failure from preparing, which the app showed at the time.
      [System.IO.File]::WriteAllText($statePath, '{"formatVersion": 1, "status": "failed", "message": "Update download failed."}')
      Assert-GpTrue -Condition ($null -eq (Get-GpTestOutcome -Directory $root)) -Message "Without a recorded install request, nothing should be reported."

      Invoke-GpTestTool -FilePath $script:probePath -ArgumentList @("record", $root, "1.2.3", "msi", "https://example.invalid/a.msi") | Out-Null

      [System.IO.File]::WriteAllText($statePath, '{"formatVersion": 1, "status": "applying", "message": "Applying update..."}')
      Assert-GpTrue -Condition ($null -eq (Get-GpTestOutcome -Directory $root)) -Message "An install still under way should not be reported."

      [System.IO.File]::WriteAllText($statePath, '{"formatVersion": 1, "status": "completed", "message": "MSI installation completed."}')
      $outcome = Get-GpTestOutcome -Directory $root
      Assert-GpTrue -Condition ($null -ne $outcome -and -not [bool]$outcome["failed"]) -Message "A completed install is an outcome, not a failure."
      Assert-GpTrue -Condition (-not $outcome.Contains("failureReason")) -Message "A completed install has no failure reason."
    } finally {
      Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
  }

  It "removes the downloads at launch once an install has finished: <Status>" -TestCases @(
    @{ Status = "completed"; Kept = $false }
    @{ Status = "failed"; Kept = $false }
    @{ Status = "applying"; Kept = $true }
    @{ Status = "readyToApply"; Kept = $true }
    @{ Status = "downloading"; Kept = $true }
  ) {
    param([string]$Status, [bool]$Kept)

    if ($null -eq $script:probePath) {
      Set-ItResult -Skipped -Because "it needs GPUpdaterCore built here, which happens only off Windows"
      return
    }

    $root = New-GpTestRoot
    try {
      $download = Join-Path $root "downloads/run/update.msi"
      Ensure-GpDirectory -Path (Split-Path -Parent $download) | Out-Null
      [System.IO.File]::WriteAllText($download, "x")
      Invoke-GpTestTool -FilePath $script:probePath -ArgumentList @("record", $root, "1.2.3", "msi", "https://example.invalid/a.msi") | Out-Null
      [System.IO.File]::WriteAllText((Join-Path $root "update-state.json"), (@{ formatVersion = 1; status = $Status } | ConvertTo-Json))
      $result = Invoke-GpTestTool -FilePath $script:probePath -ArgumentList @("remove-downloads", $root)
      Assert-GpEqual -Actual $result.ExitCode -Expected 0 -Message "The probe should succeed."
      Assert-GpEqual -Actual (Test-Path $download) -Expected $Kept -Message "Whether the download is kept after '$Status'."
    } finally {
      Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
  }

  It "sees an update as another process's only while that process runs" {
    if ($null -eq $script:ownerProbePath) {
      Set-ItResult -Skipped -Because "it needs GPUpdaterCore built here, or GP_UPDATE_OWNER_PROBE_PATH"
      return
    }

    $root = New-GpTestRoot
    $process = $null
    try {
      $planPath = Join-Path $root "update-plan.json"
      $isOwned = {
        param($Execution)
        [System.IO.File]::WriteAllText($planPath, (@{ formatVersion = 1; execution = $Execution } | ConvertTo-Json -Depth 5))
        (Invoke-GpTestTool -FilePath $script:ownerProbePath -ArgumentList @("owned", $root)).Output
      }

      # The app window that prepared the update: it runs until its standard
      # input closes.
      $startInfo = [System.Diagnostics.ProcessStartInfo]::new($script:ownerProbePath, "owner")
      $startInfo.UseShellExecute = $false
      $startInfo.RedirectStandardInput = $true
      $startInfo.RedirectStandardOutput = $true
      if ($null -ne $script:libraryPath) {
        $startInfo.Environment["LD_LIBRARY_PATH"] = $script:libraryPath
      }
      $process = [System.Diagnostics.Process]::Start($startInfo)
      $owner = $process.StandardOutput.ReadLine() | ConvertFrom-Json -AsHashtable
      Assert-GpEqual -Actual $owner["pid"] -Expected $process.Id -Message "The record should name the process."
      Assert-GpTrue -Condition (-not [string]::IsNullOrEmpty($owner["processStart"])) -Message "The record should say when the process started."

      Assert-GpEqual -Actual (& $isOwned @{ owner = $owner }) -Expected "true" -Message "The owner is still running."
      Assert-GpEqual -Actual (& $isOwned @{ owner = @{ pid = $owner["pid"]; processStart = "1" } }) -Expected "false" -Message "Another process was given the same ID."
      Assert-GpEqual -Actual (& $isOwned @{ owner = @{ pid = $owner["pid"] } }) -Expected "true" -Message "With no start time recorded, a running process counts as the owner."
      Assert-GpEqual -Actual (& $isOwned @{}) -Expected "false" -Message "A plan from an older version has no owner."

      $process.StandardInput.Close()
      Assert-GpTrue -Condition ($process.WaitForExit(30000)) -Message "The owner should exit."
      Assert-GpEqual -Actual (& $isOwned @{ owner = $owner }) -Expected "false" -Message "The owner has exited."
    } finally {
      if ($null -ne $process -and -not $process.HasExited) {
        $process.Kill()
      }
      Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
  }

  It "never deletes a plan written while a launch is clearing up" {
    if ($null -eq $script:ownerProbePath) {
      Set-ItResult -Skipped -Because "it needs GPUpdaterCore built here, or GP_UPDATE_OWNER_PROBE_PATH"
      return
    }

    $root = New-GpTestRoot
    $launch = $null
    $writer = $null
    try {
      $planPath = Join-Path $root "update-plan.json"
      [System.IO.File]::WriteAllText($planPath, '{"formatVersion": 1}')
      [System.IO.File]::WriteAllText((Join-Path $root "update-state.json"), '{"formatVersion": 1, "status": "readyToApply"}')
      $start = {
        param([string]$Command)
        $startInfo = [System.Diagnostics.ProcessStartInfo]::new($script:ownerProbePath)
        $startInfo.ArgumentList.Add($Command)
        $startInfo.ArgumentList.Add($root)
        $startInfo.UseShellExecute = $false
        $startInfo.RedirectStandardInput = $true
        $startInfo.RedirectStandardOutput = $true
        if ($null -ne $script:libraryPath) {
          $startInfo.Environment["LD_LIBRARY_PATH"] = $script:libraryPath
        }
        [System.Diagnostics.Process]::Start($startInfo)
      }

      # A new window has found an old update and is about to clear it when
      # another window starts one of its own.
      $launch = & $start "launch-paused"
      Assert-GpEqual -Actual $launch.StandardOutput.ReadLine() -Expected "clearing" -Message "The launch should clear the old update."
      $writer = & $start "write-plan"
      Start-Sleep -Milliseconds 500
      $launch.StandardInput.WriteLine()
      Assert-GpTrue -Condition ($launch.WaitForExit(30000)) -Message "The launch should finish."
      Assert-GpTrue -Condition ($writer.WaitForExit(30000)) -Message "The other window should finish."
      Assert-GpEqual -Actual $writer.ExitCode -Expected 0 -Message "The new plan should be written."
      Assert-GpTrue -Condition (Test-Path $planPath) -Message "The new plan should survive the clearing."
      Assert-GpEqual -Actual (Get-GpJsonFile -Path $planPath)["test"] -Expected "new" -Message "The plan should be the new one."

      # A launch that stays stuck there: the other window gives up, changing
      # nothing, and can try again once the launch is done.
      [System.IO.File]::WriteAllText($planPath, '{"formatVersion": 1}')
      [System.IO.File]::WriteAllText((Join-Path $root "update-state.json"), '{"formatVersion": 1, "status": "readyToApply"}')
      $launch = & $start "launch-paused"
      Assert-GpEqual -Actual $launch.StandardOutput.ReadLine() -Expected "clearing" -Message "The launch should clear the old update again."
      $refused = Invoke-GpTestTool -FilePath $script:ownerProbePath -ArgumentList @("write-plan", $root)
      Assert-GpEqual -Actual $refused.ExitCode -Expected 1 -Message "Without the lock, no plan should be written."
      Assert-GpMatch -Actual $refused.Output -Pattern "check for updates again" -Message "The error should say to try again."
      Assert-GpEqual -Actual ([System.IO.File]::ReadAllText($planPath)) -Expected '{"formatVersion": 1}' -Message "The old plan should be untouched."
      $launch.StandardInput.WriteLine()
      Assert-GpTrue -Condition ($launch.WaitForExit(30000)) -Message "The stuck launch should finish."
      $retry = Invoke-GpTestTool -FilePath $script:ownerProbePath -ArgumentList @("write-plan", $root)
      Assert-GpEqual -Actual $retry.ExitCode -Expected 0 -Message "The second try should work."
      Assert-GpEqual -Actual (Get-GpJsonFile -Path $planPath)["test"] -Expected "new" -Message "The second try should write the plan."

      # A lock file that can't be opened isn't a file system without locks.
      Remove-Item -Force (Join-Path $root "update.lock")
      Ensure-GpDirectory -Path (Join-Path $root "update.lock") | Out-Null
      [System.IO.File]::WriteAllText($planPath, '{"formatVersion": 1}')
      $refused = Invoke-GpTestTool -FilePath $script:ownerProbePath -ArgumentList @("write-plan", $root)
      Assert-GpEqual -Actual $refused.ExitCode -Expected 1 -Message "When locking fails, no plan should be written."
      Assert-GpMatch -Actual $refused.Output -Pattern "could not be locked" -Message "The error should say what failed."
      Assert-GpEqual -Actual ([System.IO.File]::ReadAllText($planPath)) -Expected '{"formatVersion": 1}' -Message "The old plan should be untouched after a failed lock."
    } finally {
      foreach ($process in @($launch, $writer)) {
        if ($null -ne $process -and -not $process.HasExited) {
          $process.Kill()
        }
      }
      Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
  }

  It "leaves an update alone at launch just after the app quit to install it" {
    if ($null -eq $script:ownerProbePath) {
      Set-ItResult -Skipped -Because "it needs GPUpdaterCore built here, or GP_UPDATE_OWNER_PROBE_PATH"
      return
    }

    $root = New-GpTestRoot
    try {
      $planPath = Join-Path $root "update-plan.json"
      $requestPath = Join-Path $root "apply-request.json"
      [System.IO.File]::WriteAllText($planPath, '{"formatVersion": 1}')
      [System.IO.File]::WriteAllText((Join-Path $root "update-state.json"), '{"formatVersion": 1, "status": "readyToApply"}')
      [System.IO.File]::WriteAllText($requestPath, '{"formatVersion": 1}')

      # The helper hasn't read the plan yet.
      Invoke-GpTestTool -FilePath $script:ownerProbePath -ArgumentList @("launch", $root) | Out-Null
      Assert-GpTrue -Condition ((Test-Path $planPath) -and (Test-Path $requestPath)) -Message "The plan and request should be left for the helper."

      # Ten minutes on, the install isn't coming.
      [System.IO.File]::SetLastWriteTimeUtc($requestPath, [DateTime]::UtcNow.AddMinutes(-10))
      Invoke-GpTestTool -FilePath $script:ownerProbePath -ArgumentList @("launch", $root) | Out-Null
      Assert-GpTrue -Condition (-not (Test-Path $planPath) -and -not (Test-Path $requestPath)) -Message "An abandoned request should be cleared."
    } finally {
      Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
  }

  It "describes msiexec exit codes in plain words" {
    if ($null -eq $script:probePath) {
      Set-ItResult -Skipped -Because "it needs GPUpdaterCore built here, which happens only off Windows"
      return
    }

    foreach ($case in @(
      @{ Code = "1602"; Pattern = "cancelled" },
      @{ Code = "1603"; Pattern = "fatal error" },
      @{ Code = "1618"; Pattern = "another installation" },
      @{ Code = "1625"; Pattern = "turned off on this computer by policy" },
      @{ Code = "4242"; Pattern = "error 4242" }
    )) {
      $result = Invoke-GpTestTool -FilePath $script:probePath -ArgumentList @("describe", $case.Code)
      Assert-GpMatch -Actual $result.Output -Pattern $case.Pattern -Message "msiexec exit code $($case.Code) should be described."
    }
  }

  It "restarts an updated AppImage with the arguments the user gave, and keeps them private" {
    if ($null -eq $script:buildRoot -or -not $IsLinux -or -not (Get-Command python3 -ErrorAction SilentlyContinue)) {
      Set-ItResult -Skipped -Because "the updater can't be built here, or python3 is missing"
      return
    }

    $output = @(& env "LD_LIBRARY_PATH=$(Get-GpTestLibraryPath)" python3 (Join-Path $script:repoRoot "tests/shared/updater-relaunch.py") 2>&1)
    Assert-GpEqual -Actual $LASTEXITCODE -Expected 0 -Message ("updater-relaunch.py should pass. Output:`n" + ($output -join "`n"))
  }
}
