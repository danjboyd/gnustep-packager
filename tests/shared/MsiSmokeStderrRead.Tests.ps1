Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# The smoke launch reads the launcher's stderr while the app it started may
# still hold that file open for writing (it inherits the handle). The read
# must share write access, and must never fail the run.
Describe "MSI smoke: reading the launcher's stderr" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\.."))
    . (Join-Path $script:repoRoot "scripts/lib/core.ps1")
    . (Join-Path $script:repoRoot "backends/msi/lib/msi.ps1")
  }

  BeforeEach {
    $script:path = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-msi-stderr-" + [guid]::NewGuid().ToString("N") + ".txt")
  }

  AfterEach {
    Remove-Item -Force -ErrorAction SilentlyContinue -LiteralPath $script:path
  }

  It "reads a file another handle still has open for writing" {
    $writer = [System.IO.FileStream]::new($script:path, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
    try {
      $bytes = [System.Text.Encoding]::UTF8.GetBytes("launcher: app missing`n")
      $writer.Write($bytes, 0, $bytes.Length)
      $writer.Flush()
      (Read-GpMsiSharedTextFile -Path $script:path).Trim() | Should -Be "launcher: app missing"
    } finally {
      $writer.Dispose()
    }
  }

  It "gives an empty string, not an error, for an empty, missing or locked file" {
    Set-Content -Path $script:path -Value $null -NoNewline
    Read-GpMsiSharedTextFile -Path $script:path | Should -Be ""
    Read-GpMsiSharedTextFile -Path ($script:path + ".missing") | Should -Be ""
    $locked = [System.IO.FileStream]::new($script:path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    try {
      { Read-GpMsiSharedTextFile -Path $script:path } | Should -Not -Throw
    } finally {
      $locked.Dispose()
    }
  }

  It "is what the smoke launch uses for both error sources" {
    $source = Get-Content -Raw -LiteralPath (Join-Path $script:repoRoot "backends/msi/lib/msi.ps1")
    $source | Should -Match 'Read-GpMsiSharedTextFile -Path \$errorSource'
    $source | Should -Not -Match 'ReadAllText\(\$errorSource\)'
  }
}
