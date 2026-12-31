Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Reusable workflow: upload-logs and log-retention-days apply to the diagnostic
# artifacts and never to the packages.
Describe "Reusable workflow log uploads" {
  BeforeAll {
    $workflow = Join-Path $PSScriptRoot "../../.github/workflows/package-gnustep-app.yml"
    $script:text = (Get-Content -Raw -LiteralPath $workflow) -replace "`r`n", "`n"
    $script:steps = @{}
    foreach ($step in ($script:text -split "(?m)^      - name: " | Select-Object -Skip 1)) {
      $script:steps[($step -split "`n")[0].Trim()] = $step
    }
  }

  It "<_> follows upload-logs and log-retention-days" -ForEach @("Upload Logs", "Upload gnustep-cli-new Diagnostics", "Upload Validation Output") {
    $script:steps[$_] | Should -Match ([regex]::Escape("always() && (inputs.upload-artifacts || inputs.upload-logs-only) && inputs.upload-logs != 'never' && (inputs.upload-logs != 'failure' || failure() || cancelled())"))
    $script:steps[$_] | Should -Match ([regex]::Escape('${{ inputs.log-retention-days || inputs.artifact-retention-days }}'))
  }

  It "<_> doesn't fail the build when the upload fails" -ForEach @("Upload Logs", "Upload gnustep-cli-new Diagnostics", "Upload Validation Output") {
    $script:steps[$_] | Should -Match "(?m)^        continue-on-error: true$"
  }

  It "uploads no logs without the packages unless upload-logs-only is set" {
    $script:text | Should -Match "(?m)^      upload-logs-only:\n        required: false\n        type: boolean\n        default: false$"
  }

  It "<_> leaves out packages and unpacked copies of them" -ForEach @("Upload Logs", "Upload Validation Output") {
    foreach ($pattern in @("appimage_extracted_*/**", "mount-*/**", "*.AppImage", "*.msi", "*.dmg")) {
      $script:steps[$_] | Should -Match ("(?m)^            !\S.*/\*\*/{0}$" -f [regex]::Escape($pattern))
    }
  }

  It "leaves the packages alone" {
    $script:steps["Upload Package Artifacts"] | Should -Match "(?m)^        if: \$\{\{ inputs\.upload-artifacts \}\}$"
    $script:steps["Upload Package Artifacts"] | Should -Not -Match "upload-logs|log-retention-days|continue-on-error"
  }
}
