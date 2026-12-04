Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# A perUser MSI run with ALLUSERS=1 installs into one user's LocalAppData and
# HKCU, but puts its shortcut in the all-users Start menu. The package refuses
# that; perMachine packages carry no such condition.
Describe "MSI install scope guard" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\.."))
    . (Join-Path $script:repoRoot "scripts/lib/core.ps1")
    . (Join-Path $script:repoRoot "backends/msi/lib/msi.ps1")
  }

  It "refuses ALLUSERS=1 on a new perUser install, and still allows repair and uninstall" {
    $xml = Get-GpMsiInstallScopeGuardXml -Config ([pscustomobject]@{ InstallScope = "perUser"; ProductName = "Sample [Beta] & Co" })
    $xml | Should -Match '<!\[CDATA\[Installed OR NOT \(ALLUSERS = 1\)\]\]>'
    $xml | Should -Match 'Message="Sample \[\\\[\]Beta\[\\\]\] &amp; Co installs for the current user only\. Run the installer without ALLUSERS=1\."'
    $doc = [xml]("<Product>" + $xml + "</Product>")
    $doc.Product.Condition.'#cdata-section' | Should -Be "Installed OR NOT (ALLUSERS = 1)"
  }

  It "adds nothing to a perMachine package" {
    Get-GpMsiInstallScopeGuardXml -Config ([pscustomobject]@{ InstallScope = "perMachine"; ProductName = "Sample" }) | Should -Be ""
  }

  It "is rendered into Product.wxs" {
    $template = Get-Content -Raw -LiteralPath (Join-Path $script:repoRoot "backends/msi/assets/Product.wxs.template")
    $template | Should -Match "__INSTALL_SCOPE_GUARD__"
    $source = Get-Content -Raw -LiteralPath (Join-Path $script:repoRoot "backends/msi/lib/msi.ps1")
    $source | Should -Match '"__INSTALL_SCOPE_GUARD__" = Get-GpMsiInstallScopeGuardXml -Config \$Config'
  }
}
