Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Stands in for an AppImage that extracts itself into TMPDIR, as the runtime
# does, and stays up until the smoke launch stops it.
Describe "AppImage smoke launch cleanup" -Skip:(-not $IsLinux) {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "../.."))
    . (Join-Path $script:repoRoot "scripts/lib/core.ps1")
    . (Join-Path $script:repoRoot "backends/appimage/lib/appimage.ps1")

    $script:work = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-smoke-cleanup-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force -Path $script:work | Out-Null
    $script:outside = Join-Path $script:work "outside.txt"
    Set-Content -Path $script:outside -Value "keep"
    $script:artifact = Join-Path $script:work "Fake.AppImage"
    Set-Content -Path $script:artifact -Value @"
#!/bin/sh
mkdir -p "`$TMPDIR/appimage_extracted_abc/usr"
ln -s "$script:work" "`$TMPDIR/appimage_extracted_abc/link"
touch "`$TMPDIR/app-scratch"
exec sleep 60
"@
    & chmod +x $script:artifact

    $context = Get-GpManifestContext -Path (Join-Path $script:repoRoot "examples/sample-linux/package.manifest.json")
    $config = Get-GpAppImageConfig -Context $context
    $config.ArtifactPlan.ArtifactPath = $script:artifact
    $script:result = Invoke-GpAppImageSmoke -Context $context -Config $config -ValidationPlan (Get-GpValidationPlan -Context $context) -ValidationRoot $script:work -SmokeLog (Join-Path $script:work "smoke.log")
  }

  AfterAll {
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:work
  }

  It "removes the extracted AppImage of an app it had to stop" {
    $script:result.Outcome | Should -Be "process-remained-running-through-startup-window"
    $script:result.SmokeLog | Should -Exist
    (Join-Path $script:work "smoke-env/tmp/app-scratch") | Should -Exist
    (Join-Path $script:work "smoke-env/tmp/appimage_extracted_abc") | Should -Not -Exist
  }

  It "doesn't follow links out of it" {
    $script:outside | Should -Exist
  }
}
