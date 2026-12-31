Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# hdiutil sometimes fails with "Resource busy" while the disk-image service is
# still releasing an earlier image (main run 50498222665 failed this way). The
# DMG backend retries such a call. These tests run a fake hdiutil, so they need
# no macOS.
Describe "DMG: hdiutil 'Resource busy' retry" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\\.."))
    . (Join-Path $script:repoRoot "scripts\\lib\\core.ps1")
    . (Join-Path $script:repoRoot "backends\\dmg\\lib\\dmg.ps1")
    $script:GpDmgBusyRetryDelaySeconds = 0

    # A fake hdiutil that prints $Message and exits 1 for its first
    # $FailCount runs, then succeeds. It counts runs in a file beside it.
    function New-FakeHdiutil {
      param([int]$FailCount, [string]$Message)
      $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-busy-" + [guid]::NewGuid().ToString("N"))
      New-Item -ItemType Directory -Path $dir | Out-Null
      $script = Join-Path $dir "hdiutil"
      $counter = Join-Path $dir "count"
      Set-Content -LiteralPath $counter -Value "0"
      @(
        "#!/bin/sh"
        "n=`$(cat '$counter'); n=`$((n + 1)); echo `$n > '$counter'"
        "if [ `$n -le $FailCount ]; then echo 'hdiutil: create failed - $Message' >&2; exit 1; fi"
        "echo 'created: ok'"
      ) | Set-Content -LiteralPath $script
      & chmod +x $script
      return [pscustomobject]@{ Path = $script; Counter = $counter; Log = (Join-Path $dir "dmg.log") }
    }
  }

  It "retries a busy hdiutil call and succeeds once it clears" -Skip:$IsWindows {
    $fake = New-FakeHdiutil -FailCount 2 -Message "Resource busy"
    $result = Invoke-GpDmgTool -FilePath $fake.Path -ArgumentList @("create", "x.dmg") -LogPath $fake.Log -Quiet
    $result.ExitCode | Should -Be 0
    (Get-Content -LiteralPath $fake.Counter).Trim() | Should -Be "3"
    (Get-Content -LiteralPath $fake.Log -Raw) | Should -Match "retrying in 0s \(attempt 3 of 4\)"
  }

  It "gives up after the last attempt and reports the busy error" -Skip:$IsWindows {
    $fake = New-FakeHdiutil -FailCount 10 -Message "Resource busy"
    { Invoke-GpDmgTool -FilePath $fake.Path -ArgumentList @("create", "x.dmg") -LogPath $fake.Log -Quiet } |
      Should -Throw -ExpectedMessage "*failed with exit code 1*Resource busy*"
    (Get-Content -LiteralPath $fake.Counter).Trim() | Should -Be "4"
  }

  It "does not retry other hdiutil failures" -Skip:$IsWindows {
    $fake = New-FakeHdiutil -FailCount 1 -Message "No space left on device"
    { Invoke-GpDmgTool -FilePath $fake.Path -ArgumentList @("create", "x.dmg") -LogPath $fake.Log -Quiet } |
      Should -Throw -ExpectedMessage "*No space left on device*"
    (Get-Content -LiteralPath $fake.Counter).Trim() | Should -Be "1"
  }

  It "returns a busy failure once under -AllowFailure after retrying" -Skip:$IsWindows {
    $fake = New-FakeHdiutil -FailCount 10 -Message "Resource busy"
    $result = Invoke-GpDmgTool -FilePath $fake.Path -ArgumentList @("attach", "x.dmg") -LogPath $fake.Log -AllowFailure -Quiet
    $result.ExitCode | Should -Be 1
    (Get-Content -LiteralPath $fake.Counter).Trim() | Should -Be "4"
  }
}
