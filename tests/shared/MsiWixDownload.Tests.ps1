Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Describe "MSI WiX download check" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "../.."))
    . (Join-Path $script:repoRoot "scripts/lib/core.ps1")
    . (Join-Path $script:repoRoot "backends/msi/lib/msi.ps1")
    $script:defaultWix = (Get-Content -Raw (Join-Path $script:repoRoot "defaults/backends/msi/defaults.json") | ConvertFrom-Json -AsHashtable)["backends"]["msi"]["wix"]
  }

  BeforeEach {
    $script:zip = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-wix-" + [guid]::NewGuid().ToString("N") + ".zip")
    [System.IO.File]::WriteAllText($script:zip, "abc")
    $script:abc = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  }

  AfterEach {
    Remove-Item -Force -ErrorAction SilentlyContinue -LiteralPath $script:zip
  }

  It "knows the SHA-256 of the default download" {
    Get-GpMsiWixSha256 -WixConfig $script:defaultWix | Should -Match '\A[0-9a-f]{64}\z'
  }

  It "takes the manifest's SHA-256, and knows none for another download without one" {
    Get-GpMsiWixSha256 -WixConfig @{ downloadUrl = "https://example.org/wix.zip"; sha256 = $script:abc.ToUpperInvariant() } | Should -Be $script:abc
    Get-GpMsiWixSha256 -WixConfig @{ downloadUrl = "https://example.org/wix.zip" } | Should -BeNullOrEmpty
    { Get-GpMsiWixSha256 -WixConfig @{ downloadUrl = "https://example.org/wix.zip"; sha256 = "abc" } } | Should -Throw "*64 hexadecimal digits*"
  }

  It "keeps a download that matches" {
    Assert-GpMsiWixDownload -Path $script:zip -Sha256 $script:abc -Uri "https://example.org/wix.zip"
    Test-Path -LiteralPath $script:zip | Should -BeTrue
  }

  It "deletes a download that doesn't match, and stops" {
    { Assert-GpMsiWixDownload -Path $script:zip -Sha256 ("0" * 64) -Uri "https://example.org/wix.zip" } | Should -Throw "*example.org/wix.zip*$($script:abc)*"
    Test-Path -LiteralPath $script:zip | Should -BeFalse
  }
}
