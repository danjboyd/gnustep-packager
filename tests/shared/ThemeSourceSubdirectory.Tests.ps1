Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# themeInputs[].sourceSubdirectory: a theme that builds from a directory of a
# multi-theme repository (funthemes builds Gumdrop from Themes/Gumdrop).
Describe "Theme input sourceSubdirectory" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\.."))
    $script:baseManifestPath = Join-Path $script:repoRoot "examples/sample-gui/package.manifest.json"
    . (Join-Path $script:repoRoot "scripts/lib/core.ps1")

    function New-GpSubdirectoryContext {
      param(
        [Parameter(Mandatory = $true)][string]$TempRoot,
        [string]$Workspace,
        [string]$SourceSubdirectory,
        [string]$Repo,
        [string]$Ref
      )

      $manifest = Get-GpJsonFile -Path $script:baseManifestPath
      $manifest.Remove("packagedDefaults")
      $manifest["payload"]["stageRoot"] = (Join-Path $TempRoot "stage")
      $manifest["outputs"]["root"] = (Join-Path $TempRoot "dist")
      $manifest["outputs"]["packageRoot"] = (Join-Path $TempRoot "dist/packages")
      $manifest["outputs"]["logRoot"] = (Join-Path $TempRoot "dist/logs")
      $manifest["outputs"]["tempRoot"] = (Join-Path $TempRoot "dist/tmp")
      $manifest["outputs"]["validationRoot"] = (Join-Path $TempRoot "dist/validation")
      $themeInput = [ordered]@{
        name = "SubTheme"
        platforms = @("linux")
        required = $true
        default = $false
        # Leaves a marker where it ran; the bundle itself is prebuilt below.
        build = @{ command = "Set-Content -Path built-here.txt -Value (Get-Location).Path" }
      }
      if ($Repo) { $themeInput["repo"] = $Repo; if ($Ref) { $themeInput["ref"] = $Ref } } else { $themeInput["workspacePath"] = $Workspace }
      if ($SourceSubdirectory) { $themeInput["sourceSubdirectory"] = $SourceSubdirectory }
      $manifest["themeInputs"] = @($themeInput)

      $manifestPath = Join-Path (Split-Path -Parent $script:baseManifestPath) ("pester-theme-subdir-" + [guid]::NewGuid().ToString("N") + ".json")
      $manifest | ConvertTo-Json -Depth 20 | Set-Content -Path $manifestPath -Encoding utf8
      try {
        $context = Get-GpManifestContext -Path $manifestPath
      } finally {
        Remove-Item -Force -ErrorAction SilentlyContinue $manifestPath
      }
      $stageRoot = Resolve-GpManifestPath -Context $context -RelativePath $context.Manifest["payload"]["stageRoot"]
      foreach ($folder in @("app", "runtime", "metadata")) {
        New-Item -ItemType Directory -Force -Path (Join-Path $stageRoot $folder) | Out-Null
      }
      return $context
    }

    function New-GpMultiThemeWorkspace([string]$TempRoot) {
      # Like funthemes: no top-level makefile, the theme under Themes/<name>,
      # and a shared folder beside Themes.
      $workspace = Join-Path $TempRoot "funthemes"
      $bundle = Join-Path $workspace "Themes/SubTheme/SubTheme.theme"
      New-Item -ItemType Directory -Force -Path (Join-Path $bundle "Resources") | Out-Null
      New-Item -ItemType Directory -Force -Path (Join-Path $workspace "Shared") | Out-Null
      Set-Content -Path (Join-Path $bundle "SubTheme.dll") -Value "fixture executable"
      Set-Content -Path (Join-Path $bundle "Resources/Info-gnustep.plist") -Value "{ NSExecutable = SubTheme; }"
      return $workspace
    }
  }

  BeforeEach {
    $script:tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-theme-subdir-" + [guid]::NewGuid().ToString("N"))
    # A "linux" input with no backend: the host platform decides, so pin it.
    $script:originalGetPlatform = ${function:Get-GpHostPlatform}
    ${function:Get-GpHostPlatform} = { return "linux" }
  }

  AfterEach {
    ${function:Get-GpHostPlatform} = $script:originalGetPlatform
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:tempRoot
  }

  It "accepts a relative directory and refuses rooted, '..' and empty values" {
    Get-GpThemeSourceSubdirectoryProblem -Value "Themes/Gumdrop" | Should -BeNullOrEmpty
    Get-GpThemeSourceSubdirectoryProblem -Value "Themes\Gumdrop\" | Should -BeNullOrEmpty
    Get-GpThemeSourceSubdirectoryProblem -Value "/opt/themes" | Should -BeLike "*must be relative*"
    Get-GpThemeSourceSubdirectoryProblem -Value "C:\themes" | Should -BeLike "*must be relative*"
    Get-GpThemeSourceSubdirectoryProblem -Value "Themes/../../etc" | Should -BeLike "*'..' isn't allowed*"
    Get-GpThemeSourceSubdirectoryProblem -Value "./" | Should -BeLike "*must name a directory*"
    Get-GpThemeSourceSubdirectoryProblem -Value "" | Should -BeLike "*non-empty string*"
    Get-GpThemeSourceSubdirectoryProblem -Value 3 | Should -BeLike "*non-empty string*"

    $manifest = Get-GpJsonFile -Path $script:baseManifestPath
    $manifest["themeInputs"] = @(@{ name = "Gumdrop"; repo = "https://example.invalid/funthemes.git"; platforms = @("linux"); required = $true; sourceSubdirectory = "../Gumdrop" })
    @(Test-GpManifest -Manifest $manifest) | Where-Object { $_ -like "themeInputs*sourceSubdirectory*'..'*" } | Should -Not -BeNullOrEmpty
    $manifest["themeInputs"][0]["sourceSubdirectory"] = "Themes/Gumdrop"
    @(Test-GpManifest -Manifest $manifest) | Where-Object { $_ -like "*sourceSubdirectory*" } | Should -BeNullOrEmpty
  }

  It "builds in the subdirectory, stages the bundle found there, and records it in the report" {
    if ($IsWindows) {
      Set-ItResult -Skipped -Because "the fixture theme input is Linux-only"
      return
    }
    $workspace = New-GpMultiThemeWorkspace -TempRoot $script:tempRoot
    $context = New-GpSubdirectoryContext -TempRoot $script:tempRoot -Workspace $workspace -SourceSubdirectory "Themes/SubTheme"

    $result = Invoke-GpThemeProvisioning -Context $context
    Test-Path (Join-Path $workspace "Themes/SubTheme/built-here.txt") | Should -BeTrue
    Test-Path (Join-Path $workspace "built-here.txt") | Should -BeFalse
    @($result.Themes).Count | Should -Be 1
    Test-Path -LiteralPath $result.Themes[0].StagedPath -PathType Container | Should -BeTrue
    Get-Content -Raw -LiteralPath $result.LogPath | Should -Match "SUBDIR\s+Themes/SubTheme"
    $report = Get-GpJsonFile -Path $result.ReportPath
    $report["themes"][0]["source"]["sourceSubdirectory"] | Should -Be "Themes/SubTheme"

    # The same input reuses the result; another subdirectory rebuilds.
    (Invoke-GpThemeProvisioning -Context $context).Reused | Should -BeTrue
    New-Item -ItemType Directory -Force -Path (Join-Path $workspace "Themes/Other") | Out-Null
    Copy-Item -Recurse -Path (Join-Path $workspace "Themes/SubTheme/SubTheme.theme") -Destination (Join-Path $workspace "Themes/Other/")
    $moved = New-GpSubdirectoryContext -TempRoot $script:tempRoot -Workspace $workspace -SourceSubdirectory "Themes/Other"
    $rebuilt = Invoke-GpThemeProvisioning -Context $moved
    $rebuilt.Reused | Should -BeFalse
    Test-Path (Join-Path $workspace "Themes/Other/built-here.txt") | Should -BeTrue
  }

  It "clones a multi-theme repo, checks out the pinned ref, and builds in its subdirectory (no network)" {
    if ($IsWindows) {
      Set-ItResult -Skipped -Because "the fixture theme input is Linux-only"
      return
    }
    # A local repo stands in for funthemes: commit A has Themes/SubTheme;
    # commit B moves it, so only the pinned ref has the subdirectory.
    $origin = New-GpMultiThemeWorkspace -TempRoot $script:tempRoot
    $git = @("-C", $origin, "-c", "user.name=fixture", "-c", "user.email=fixture@example.invalid")
    & git -C $origin init -q
    & git @git add -A
    & git @git commit -q -m "A: Themes/SubTheme"
    $pinned = (& git -C $origin rev-parse HEAD).Trim()
    & git @git mv Themes/SubTheme Themes/Moved
    & git @git commit -q -m "B: moved"

    $context = New-GpSubdirectoryContext -TempRoot $script:tempRoot -Repo $origin -Ref $pinned -SourceSubdirectory "Themes/SubTheme"
    $result = Invoke-GpThemeProvisioning -Context $context
    @($result.Themes).Count | Should -Be 1
    $log = Get-Content -Raw -LiteralPath $result.LogPath
    $log | Should -Match "SUBDIR\s+Themes/SubTheme"
    $log | Should -Match ("COMMIT\s+" + $pinned)
    $report = Get-GpJsonFile -Path $result.ReportPath
    $report["themes"][0]["source"]["sourceSubdirectory"] | Should -Be "Themes/SubTheme"
    $report["themes"][0]["source"]["resolvedCommit"] | Should -Be $pinned
    Test-Path -LiteralPath $result.Themes[0].StagedPath -PathType Container | Should -BeTrue

    # Without the pin, the tip has no Themes/SubTheme: a clear error, not a root build.
    $tip = New-GpSubdirectoryContext -TempRoot (Join-Path $script:tempRoot "tip") -Repo $origin -SourceSubdirectory "Themes/SubTheme"
    { Invoke-GpThemeProvisioning -Context $tip } | Should -Throw "*sourceSubdirectory 'Themes/SubTheme' was not found in the theme's source*"
  }

  It "fails a required theme input whose subdirectory isn't in the source" {
    if ($IsWindows) {
      Set-ItResult -Skipped -Because "the fixture theme input is Linux-only"
      return
    }
    $workspace = New-GpMultiThemeWorkspace -TempRoot $script:tempRoot
    $context = New-GpSubdirectoryContext -TempRoot $script:tempRoot -Workspace $workspace -SourceSubdirectory "Themes/Missing"
    { Invoke-GpThemeProvisioning -Context $context } | Should -Throw "*sourceSubdirectory 'Themes/Missing' was not found in the theme's source*"
  }

  It "builds at the source root without a sourceSubdirectory, as before" {
    if ($IsWindows) {
      Set-ItResult -Skipped -Because "the fixture theme input is Linux-only"
      return
    }
    $workspace = New-GpMultiThemeWorkspace -TempRoot $script:tempRoot
    $context = New-GpSubdirectoryContext -TempRoot $script:tempRoot -Workspace $workspace
    Invoke-GpThemeProvisioning -Context $context | Out-Null
    Test-Path (Join-Path $workspace "built-here.txt") | Should -BeTrue
    Test-Path (Join-Path $workspace "Themes/SubTheme/built-here.txt") | Should -BeFalse
    $report = Get-GpJsonFile -Path (Get-GpThemePayloadReportPath -Context $context)
    $report["themes"][0]["source"]["sourceSubdirectory"] | Should -BeNullOrEmpty
  }
}
