Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# A smoke launch that only the manifest asked for must stay off the user's
# screen. No real display is used here: the ones in DISPLAY don't exist.
Describe "AppImage smoke launch display" -Skip:(-not $IsLinux) {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "../.."))
    . (Join-Path $script:repoRoot "scripts/lib/core.ps1")
    . (Join-Path $script:repoRoot "backends/appimage/lib/appimage.ps1")
    $script:names = @("DISPLAY", "WAYLAND_DISPLAY", "WAYLAND_SOCKET", "XAUTHORITY")
    $script:saved = @{}
    foreach ($name in $script:names) { $script:saved[$name] = [Environment]::GetEnvironmentVariable($name) }

    $script:context = Get-GpManifestContext -Path (Join-Path $script:repoRoot "examples/sample-linux/package.manifest.json")
    $script:config = Get-GpAppImageConfig -Context $script:context
    $script:plan = Get-GpValidationPlan -Context $script:context

    function Invoke-GpTestSmoke {
      param([switch]$RunSmoke)
      return (Invoke-GpAppImageValidationSmoke -Context $script:context -Config $script:config -ValidationPlan $script:plan `
        -ValidationRoot $script:work -SmokeLog (Join-Path $script:work "smoke.log") -LogPath (Join-Path $script:work "validate.log") `
        -RunSmoke:$RunSmoke)
    }
  }

  BeforeEach {
    $script:work = Join-Path ([System.IO.Path]::GetTempPath()) ("gp display " + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force -Path $script:work | Out-Null
    foreach ($name in $script:names) { [Environment]::SetEnvironmentVariable($name, $null) }
    $script:seen = $null
  }

  AfterEach {
    foreach ($name in $script:names) { [Environment]::SetEnvironmentVariable($name, $script:saved[$name]) }
    Remove-Item -Recurse -Force -LiteralPath $script:work -ErrorAction SilentlyContinue
  }

  Context "choosing the display" {
    BeforeEach {
      Mock Invoke-GpAppImageSmoke {
        $script:seen = @{ Display = $DisplayEnvironment }
        return [pscustomobject]@{ Mode = "launch-only"; Outcome = "process-exited-cleanly"; MarkerPath = $null; DocumentPath = $null; SmokeLog = $SmokeLog }
      }
      Mock Stop-GpAppImagePrivateDisplay {}
    }

    It "uses the caller's display with -RunSmoke" {
      [Environment]::SetEnvironmentVariable("DISPLAY", ":987")
      Mock Start-GpAppImagePrivateDisplay { throw "not expected" }
      (Invoke-GpTestSmoke -RunSmoke).Outcome | Should -Be "process-exited-cleanly"
      $script:seen.Display | Should -BeNullOrEmpty
      ($null -eq $script:seen.Display) | Should -BeTrue
    }

    It "uses only a private display without -RunSmoke, and stops it" {
      [Environment]::SetEnvironmentVariable("DISPLAY", ":987")
      [Environment]::SetEnvironmentVariable("WAYLAND_DISPLAY", "wayland-987")
      Mock Start-GpAppImagePrivateDisplay { [pscustomobject]@{ Root = "x"; Process = $null; Environment = [ordered]@{ DISPLAY = ":55"; XAUTHORITY = "/x" } } }
      (Invoke-GpTestSmoke).Outcome | Should -Be "process-exited-cleanly"
      @($script:seen.Display.Keys) | Should -Be @("DISPLAY", "XAUTHORITY")
      $script:seen.Display["DISPLAY"] | Should -Be ":55"
      Should -Invoke Stop-GpAppImagePrivateDisplay -Times 1 -Exactly -ParameterFilter { $Display.Environment["DISPLAY"] -eq ":55" }
    }

    It "stops the private display when the launch fails" {
      Mock Start-GpAppImagePrivateDisplay { [pscustomobject]@{ Root = "x"; Process = $null; Environment = [ordered]@{ DISPLAY = ":55" } } }
      Mock Invoke-GpAppImageSmoke { throw "the app failed" }
      { Invoke-GpTestSmoke } | Should -Throw "the app failed"
      Should -Invoke Stop-GpAppImagePrivateDisplay -Times 1 -Exactly
    }

    It "skips the launch, and says so, when <Variable> is set and there is no private display" -ForEach @(
      @{ Variable = "DISPLAY"; Value = ":987" }
      @{ Variable = "WAYLAND_DISPLAY"; Value = "wayland-987" }
    ) {
      [Environment]::SetEnvironmentVariable($Variable, $Value)
      Mock Start-GpAppImagePrivateDisplay { $null }
      Mock Write-Warning {}
      (Invoke-GpTestSmoke).Outcome | Should -Be "skipped-no-private-display"
      Should -Invoke Invoke-GpAppImageSmoke -Times 0 -Exactly
      Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -like "*SKIPPED*" }
      Get-Content -Raw (Join-Path $script:work "smoke.log") | Should -Match "SKIPPED"
      Get-Content -Raw (Join-Path $script:work "smoke.log") | Should -Not -Match "succeeded"
      Get-Content -Raw (Join-Path $script:work "validate.log") | Should -Match "WARNING: .*SKIPPED"
    }

    It "launches with no display when nobody has one" {
      Mock Start-GpAppImagePrivateDisplay { $null }
      (Invoke-GpTestSmoke).Outcome | Should -Be "process-exited-cleanly"
      ($null -ne $script:seen.Display) | Should -BeTrue
      $script:seen.Display.Count | Should -Be 0
    }
  }

  It "gives the app no display but the one it was handed, whatever smoke.environment says" {
    # Stands in for the AppImage: records its environment and exits.
    $artifact = Join-Path $script:work "Fake.AppImage"
    $record = Join-Path $script:work "environment.txt"
    Set-Content -Path $artifact -Value @('#!/bin/sh', "env > '$record'")
    & chmod +x $artifact
    $context = Get-GpManifestContext -Path (Join-Path $script:repoRoot "examples/sample-linux/package.manifest.json")
    $context.Manifest["backends"]["appimage"]["smoke"]["environment"] = @{
      DISPLAY = ":986"; WAYLAND_DISPLAY = "wayland-986"; XDG_RUNTIME_DIR = "/run/user/986"; GP_TEST_KEEP = "yes"
    }
    $config = Get-GpAppImageConfig -Context $context
    $config.ArtifactPlan.ArtifactPath = $artifact
    foreach ($name in $script:names) { [Environment]::SetEnvironmentVariable($name, "caller-987") }

    $log = Join-Path $script:work "smoke.log"
    Invoke-GpAppImageSmoke -Context $context -Config $config -ValidationPlan $script:plan -ValidationRoot $script:work -SmokeLog $log -DisplayEnvironment ([ordered]@{}) | Out-Null
    $lines = @(Get-Content -Path $record)
    @($lines | Where-Object { $_ -match '^(DISPLAY|WAYLAND_DISPLAY|WAYLAND_SOCKET|XAUTHORITY)=' }) | Should -BeNullOrEmpty
    # Whole values: the random folder names can have 986 or 987 in them.
    @($lines | Where-Object { $_ -match 'caller-987|=:986|wayland-986|/run/user/986' }) | Should -BeNullOrEmpty
    $lines | Should -Contain "GP_TEST_KEEP=yes"
    Get-Content -Raw $log | Should -Match "Ignored from smoke.environment.*DISPLAY, WAYLAND_DISPLAY, XDG_RUNTIME_DIR"
  }

  It "says why there is no private display when a tool is missing" {
    Mock Get-Command { $null } -ParameterFilter { $Name -eq "Xvfb" }
    $log = Join-Path $script:work "validate.log"
    Start-GpAppImagePrivateDisplay -Root (Join-Path $script:work "display") -LogPath $log | Should -BeNullOrEmpty
    Get-Content -Raw $log | Should -Match "Xvfb isn't installed"
  }

  It "starts a display that only its cookie opens, and leaves nothing behind" {
    foreach ($tool in @("Xvfb", "xauth", "xwininfo")) {
      if ($null -eq (Get-Command $tool -ErrorAction SilentlyContinue)) { Set-ItResult -Skipped -Because "$tool isn't installed"; return }
    }
    $root = Join-Path $script:work "display"
    $display = Start-GpAppImagePrivateDisplay -Root $root -LogPath (Join-Path $script:work "validate.log")
    try {
      $display | Should -Not -BeNullOrEmpty -Because (Get-Content -Raw (Join-Path $script:work "validate.log"))
      $address = "DISPLAY=" + $display.Environment["DISPLAY"]
      & env $address ("XAUTHORITY=" + $display.Environment["XAUTHORITY"]) xwininfo -root *> $null
      $LASTEXITCODE | Should -Be 0
      & env $address "XAUTHORITY=/dev/null" xwininfo -root *> $null
      $LASTEXITCODE | Should -Not -Be 0
    } finally {
      Stop-GpAppImagePrivateDisplay -Display $display
    }
    $display.Process.HasExited | Should -BeTrue
    Test-Path -LiteralPath $root | Should -BeFalse
  }
}
