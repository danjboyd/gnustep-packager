Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# manifest-check's own checks: command syntax, and search paths against an
# already staged app. The projects are synthetic and nothing is packaged.
Describe "manifest-check" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\\.."))
    $script:baseManifestPath = Join-Path $script:repoRoot "examples/sample-linux/package.manifest.json"
    $script:cliScript = Join-Path $script:repoRoot "scripts/gnustep-packager.ps1"
    $script:pwshPath = (Get-Process -Id $PID).Path

    . (Join-Path $script:repoRoot "scripts\\lib\\core.ps1")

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

    function New-GpCheckProject {
      param(
        [string]$Kind = "pwsh",
        [string[]]$Bootstrap = @(),
        [string]$Build = "echo build",
        [string]$Stage = "echo stage",
        [string]$Program,
        # Folders to create in the stage root; none means the app isn't staged.
        [string[]]$StagedFolders = @(),
        [object]$PathPrepend = $null
      )

      $root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-manifest-check-" + [guid]::NewGuid().ToString("N"))
      New-Item -ItemType Directory -Force -Path $root | Out-Null
      foreach ($folder in $StagedFolders) {
        New-Item -ItemType Directory -Force -Path (Join-Path $root "dist/stage/$folder") | Out-Null
      }

      $manifest = Get-GpJsonFile -Path $script:baseManifestPath
      $manifest["pipeline"]["shell"] = [ordered]@{ kind = $Kind; bootstrapCommands = @($Bootstrap); environment = @{ GP_QUOTED = "it's" } }
      if (-not [string]::IsNullOrWhiteSpace($Program)) {
        $manifest["pipeline"]["shell"]["program"] = $Program
      }
      $manifest["pipeline"]["build"]["command"] = $Build
      $manifest["pipeline"]["stage"]["command"] = $Stage
      if ($null -ne $PathPrepend) {
        $manifest["launch"]["pathPrepend"] = @($PathPrepend)
      }
      $manifestPath = Join-Path $root "package.manifest.json"
      $manifest | ConvertTo-Json -Depth 20 | Set-Content -Path $manifestPath -Encoding utf8
      return [pscustomobject]@{ Root = $root; ManifestPath = $manifestPath }
    }

    # Runs manifest-check in a child pwsh, removes the project and returns the
    # exit code, the output and whether a command left ran.txt behind.
    function Invoke-GpManifestCheck {
      param(
        [Parameter(Mandatory = $true)]
        [psobject]$Project
      )

      try {
        $startInfo = [System.Diagnostics.ProcessStartInfo]::new($script:pwshPath)
        foreach ($argument in @("-NoProfile", "-File", $script:cliScript, "-Command", "manifest-check", "-Manifest", $Project.ManifestPath, "-Platform", "linux")) {
          $startInfo.ArgumentList.Add($argument)
        }
        $startInfo.WorkingDirectory = $Project.Root
        $startInfo.UseShellExecute = $false
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        $process = [System.Diagnostics.Process]::Start($startInfo)
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        return [pscustomobject]@{
          ExitCode = $process.ExitCode
          Output = $stdoutTask.Result + $stderrTask.Result
          Ran = Test-Path (Join-Path $Project.Root "ran.txt")
        }
      } finally {
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $Project.Root
      }
    }
  }

  It "accepts quoted text in bash commands and runs none of them" -Skip:([bool]$IsWindows) {
    $project = New-GpCheckProject -Kind "bash" `
      -Bootstrap @('echo "the toolchain''s file" > ran.txt', "echo 'a `"b`" c'") `
      -Build 'x="$(touch ran.txt)"; echo "it''s fine"' -Stage 'touch ran.txt'
    $result = Invoke-GpManifestCheck -Project $project
    Assert-GpEqual -Actual $result.ExitCode -Expected 0 -Message "Balanced quotes should pass. Output: $($result.Output)"
    Assert-GpEqual -Actual ($result.Output -match "syntax: ok") -Expected $true -Message "The output should say the syntax was checked."
    Assert-GpEqual -Actual $result.Ran -Expected $false -Message "No command should run."
  }

  # The line that failed a real build: inside ${X:?...}, bash reads the
  # apostrophe as an opening quote, even within double quotes.
  It "names the bootstrap line with an unmatched apostrophe, once" -Skip:([bool]$IsWindows) {
    $project = New-GpCheckProject -Kind "bash" -Bootstrap @('touch ran.txt', '. "${GNUSTEP_SH:?set GNUSTEP_SH to the toolchain''s GNUstep.sh}"')
    $result = Invoke-GpManifestCheck -Project $project
    Assert-GpEqual -Actual ($result.ExitCode -ne 0) -Expected $true -Message "An unmatched quote should fail. Output: $($result.Output)"
    Assert-GpEqual -Actual ([regex]::Matches($result.Output, "bootstrapCommands\[1\] has a bash syntax error").Count) -Expected 1 -Message "The output should name the second bootstrap line once. Output: $($result.Output)"
    Assert-GpEqual -Actual $result.Ran -Expected $false -Message "No command should run."
  }

  It "names a broken stage command in sh" -Skip:([bool]$IsWindows) {
    $result = Invoke-GpManifestCheck -Project (New-GpCheckProject -Kind "sh" -Stage 'if true; then touch ran.txt')
    Assert-GpEqual -Actual ($result.ExitCode -ne 0) -Expected $true -Message "An unfinished if should fail. Output: $($result.Output)"
    Assert-GpEqual -Actual ($result.Output -match "pipeline\.stage\.command has a sh syntax error") -Expected $true -Message "The output should name the stage command. Output: $($result.Output)"
    Assert-GpEqual -Actual $result.Ran -Expected $false -Message "No command should run."
  }

  It "accepts a construct that spans bootstrap lines, and extglob patterns" -Skip:([bool]$IsWindows) {
    $spanning = Test-GpPipelineCommandSyntax -Manifest @{ pipeline = @{
        shell = @{ kind = "bash"; bootstrapCommands = @("if true; then echo a", "fi") }
        build = @{ command = "shopt -s extglob`nls !(x)" }
        stage = @{ command = "true" }
      } }
    Assert-GpEqual -Actual ([string]::Join("; ", @($spanning.Issues))) -Expected "" -Message "Valid joined commands should pass."
    Assert-GpEqual -Actual ($null -eq $spanning.Skipped) -Expected $true -Message "The commands should have been checked."
  }

  It "checks PowerShell commands without running them" {
    $good = Invoke-GpManifestCheck -Project (New-GpCheckProject -Build "Set-Content ran.txt 'it''s'")
    Assert-GpEqual -Actual $good.ExitCode -Expected 0 -Message "A doubled quote is valid PowerShell. Output: $($good.Output)"
    Assert-GpEqual -Actual $good.Ran -Expected $false -Message "No command should run."

    $bad = Invoke-GpManifestCheck -Project (New-GpCheckProject -Build "Set-Content ran.txt 'it's'")
    Assert-GpEqual -Actual ($bad.ExitCode -ne 0) -Expected $true -Message "An unmatched quote should fail. Output: $($bad.Output)"
    Assert-GpEqual -Actual ($bad.Output -match "pipeline\.build\.command has a pwsh syntax error") -Expected $true -Message "The output should name the build command. Output: $($bad.Output)"
    Assert-GpEqual -Actual $bad.Ran -Expected $false -Message "No command should run."
  }

  It "says when it can't check the syntax" {
    foreach ($shell in @(@{ kind = "msys2-bash" }, @{ kind = "bash"; program = "/opt/custom/bash" })) {
      $check = Test-GpPipelineCommandSyntax -Manifest @{ pipeline = @{ shell = $shell; build = @{ command = "echo '" }; stage = @{ command = "true" } } }
      Assert-GpEqual -Actual @($check.Issues).Count -Expected 0 -Message "An unchecked shell should report no error."
      Assert-GpEqual -Actual ([string]::IsNullOrWhiteSpace($check.Skipped)) -Expected $false -Message "It should say why it didn't check."
    }
  }

  It "accepts a manifest whose app isn't staged yet" {
    $result = Invoke-GpManifestCheck -Project (New-GpCheckProject)
    Assert-GpEqual -Actual $result.ExitCode -Expected 0 -Message "Nothing is staged, so no search path can be missing. Output: $($result.Output)"
    Assert-GpEqual -Actual ($result.Output -match "nothing staged yet") -Expected $true -Message "The output should say the paths weren't checked."
  }

  # The sample's gnustep-gui profile supplies runtime/bin.
  It "reports the profile's runtime/bin when the staged app has none" {
    $result = Invoke-GpManifestCheck -Project (New-GpCheckProject -StagedFolders @("app", "runtime/lib"))
    Assert-GpEqual -Actual ($result.ExitCode -ne 0) -Expected $true -Message "A missing search path should fail. Output: $($result.Output)"
    Assert-GpEqual -Actual ($result.Output -match "launch\.pathPrepend lists 'runtime/bin'") -Expected $true -Message "The output should name the path. Output: $($result.Output)"
  }

  It "accepts a staged runtime/bin, an empty list and a backend token" {
    $staged = Invoke-GpManifestCheck -Project (New-GpCheckProject -StagedFolders @("app", "runtime/bin"))
    Assert-GpEqual -Actual $staged.ExitCode -Expected 0 -Message "A staged search path should pass. Output: $($staged.Output)"

    $empty = Invoke-GpManifestCheck -Project (New-GpCheckProject -StagedFolders @("app") -PathPrepend @())
    Assert-GpEqual -Actual $empty.ExitCode -Expected 0 -Message "An empty list replaces the profile's. Output: $($empty.Output)"

    $token = Invoke-GpManifestCheck -Project (New-GpCheckProject -StagedFolders @("app") -PathPrepend @("{@appRoot}/tools"))
    Assert-GpEqual -Actual $token.ExitCode -Expected 0 -Message "A token is left to the backend. Output: $($token.Output)"
  }
}
