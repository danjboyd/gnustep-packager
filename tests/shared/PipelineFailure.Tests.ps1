Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# The wrapper's exit code is what a caller sees, so each case runs it in a
# child pwsh. The manifests, commands and outputs are synthetic: nothing is
# packaged.
Describe "Packaging pipeline failures" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\\.."))
    $script:baseManifestPath = Join-Path $script:repoRoot "examples/sample-linux/package.manifest.json"
    $script:pipelineScript = Join-Path $script:repoRoot "scripts/run-packaging-pipeline.ps1"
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

    # A project in its own temporary folder, with an old package in the output
    # folder. Its build and stage commands each add a line to steps.txt, then
    # exit with the given code.
    function New-GpPipelineProject {
      param(
        [int]$BuildExitCode = 0,
        [int]$StageExitCode = 0,
        [switch]$InvalidManifest
      )

      $root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-pipeline-failure-" + [guid]::NewGuid().ToString("N"))
      $packageRoot = Join-Path $root "dist/packages"
      New-Item -ItemType Directory -Force -Path $packageRoot | Out-Null
      $stalePath = Join-Path $packageRoot "stale.AppImage"
      Set-Content -Path $stalePath -Value "old package"
      $recordPath = Join-Path $root "steps.txt"
      $quotedPath = $recordPath.Replace("'", "''")

      $manifest = Get-GpJsonFile -Path $script:baseManifestPath
      $manifest["pipeline"]["shell"] = [ordered]@{ kind = "pwsh"; program = $script:pwshPath; bootstrapCommands = @(); environment = @{} }
      $manifest["pipeline"]["build"]["command"] = "Add-Content -Path '$quotedPath' -Value 'build'; exit $BuildExitCode"
      $manifest["pipeline"]["stage"]["command"] = "Add-Content -Path '$quotedPath' -Value 'stage'; exit $StageExitCode"
      if ($InvalidManifest) {
        $manifest["compliance"] = [ordered]@{ runtimeNotices = @("not an object") }
      }
      $manifestPath = Join-Path $root "package.manifest.json"
      $manifest | ConvertTo-Json -Depth 20 | Set-Content -Path $manifestPath -Encoding utf8

      return [pscustomobject]@{ Root = $root; ManifestPath = $manifestPath; RecordPath = $recordPath; StalePath = $stalePath }
    }

    function Invoke-GpPipelineProject {
      param(
        [Parameter(Mandatory = $true)]
        [psobject]$Project
      )

      $startInfo = [System.Diagnostics.ProcessStartInfo]::new($script:pwshPath)
      foreach ($argument in @(
          "-NoProfile", "-File", $script:pipelineScript, "-Manifest", $Project.ManifestPath,
          "-SkipHostPreflight", "-SkipProvision", "-SkipSharedValidation", "-SkipPackage", "-SkipBackendValidation")) {
        $startInfo.ArgumentList.Add($argument)
      }
      $startInfo.UseShellExecute = $false
      $startInfo.RedirectStandardOutput = $true
      $startInfo.RedirectStandardError = $true

      $process = [System.Diagnostics.Process]::Start($startInfo)
      $stdoutTask = $process.StandardOutput.ReadToEndAsync()
      $stderrTask = $process.StandardError.ReadToEndAsync()
      $process.WaitForExit()

      $steps = if (Test-Path $Project.RecordPath) { [string]::Join(",", @(Get-Content -Path $Project.RecordPath)) } else { "" }
      return [pscustomobject]@{
        ExitCode = $process.ExitCode
        Steps = $steps
        Output = $stdoutTask.Result + $stderrTask.Result
        StaleContent = (Get-Content -Raw -Path $Project.StalePath).Trim()
      }
    }
  }

  It "fails on an invalid manifest, runs no step and leaves an old package alone" {
    $project = New-GpPipelineProject -InvalidManifest
    try {
      $result = Invoke-GpPipelineProject -Project $project
      Assert-GpEqual -Actual ($result.ExitCode -ne 0) -Expected $true -Message "An invalid manifest should fail the pipeline, even with an old package present. Output: $($result.Output)"
      Assert-GpEqual -Actual ($result.Output -match "Manifest validation failed") -Expected $true -Message "The output should say why."
      Assert-GpEqual -Actual ($result.Output -match "runtimeNotices") -Expected $true -Message "The output should name the invalid entry."
      Assert-GpEqual -Actual $result.Steps -Expected "" -Message "No step should have run."
      Assert-GpEqual -Actual $result.StaleContent -Expected "old package" -Message "The old package should be untouched."
    } finally {
      Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $project.Root
    }
  }

  It "stops at a failed first step" {
    $project = New-GpPipelineProject -BuildExitCode 3
    try {
      $result = Invoke-GpPipelineProject -Project $project
      Assert-GpEqual -Actual ($result.ExitCode -ne 0) -Expected $true -Message "A failed build should fail the pipeline. Output: $($result.Output)"
      Assert-GpEqual -Actual $result.Steps -Expected "build" -Message "The stage step should not run after a failed build."
    } finally {
      Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $project.Root
    }
  }

  It "fails on a later failed step when an old package is present" {
    $project = New-GpPipelineProject -StageExitCode 4
    try {
      $result = Invoke-GpPipelineProject -Project $project
      Assert-GpEqual -Actual ($result.ExitCode -ne 0) -Expected $true -Message "A failed stage should fail the pipeline. Output: $($result.Output)"
      Assert-GpEqual -Actual $result.Steps -Expected "build,stage" -Message "Both steps should have run."
      Assert-GpEqual -Actual $result.StaleContent -Expected "old package" -Message "The old package should be untouched."
    } finally {
      Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $project.Root
    }
  }

  It "succeeds when every step does" {
    $project = New-GpPipelineProject
    try {
      $result = Invoke-GpPipelineProject -Project $project
      Assert-GpEqual -Actual $result.ExitCode -Expected 0 -Message "A pipeline whose steps pass should exit 0. Output: $($result.Output)"
      Assert-GpEqual -Actual $result.Steps -Expected "build,stage" -Message "Both steps should have run."
    } finally {
      Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $project.Root
    }
  }
}
