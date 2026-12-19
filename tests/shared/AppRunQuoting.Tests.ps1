Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Manifest strings (environment values, launch arguments, app defaults) are
# written into the AppImage's AppRun shell script. These tests run the quoted
# expression through a real sh and check the result is the exact string, with
# only the documented {@...} placeholders expanded.
Describe "AppRun: shell quoting of manifest strings" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\\.."))
    . (Join-Path $script:repoRoot "scripts\\lib\\core.ps1")
    . (Join-Path $script:repoRoot "backends\\appimage\\lib\\appimage.ps1")

    # Evaluates the expression in sh with fixed root variables and returns
    # what sh printed, byte for byte.
    function Invoke-GpShExpression {
      param([string]$Expression)
      $script = @(
        'APPDIR=/appdir'
        'APP_ROOT=/appdir/app'
        'RUNTIME_ROOT=/appdir/runtime'
        'METADATA_ROOT=/appdir/metadata'
        'GP_USER_RUNTIME_DIR=/run/user/1/app-1'
        ('printf "%s" ' + $Expression)
      ) -join "`n"
      $output = & /bin/sh -c $script
      if ($LASTEXITCODE -ne 0) { throw "sh failed on: $Expression" }
      return ([string]::Join("`n", @($output)))
    }
  }

  It "keeps hostile characters literal: <Name>" -Skip:$IsWindows -TestCases @(
    @{ Name = "command substitution"; Value = 'a$(touch /tmp/gp-pwned)b' }
    @{ Name = "backticks"; Value = 'a`id`b' }
    @{ Name = "variable"; Value = '$HOME and ${PATH}' }
    @{ Name = "quotes"; Value = 'say "hi" and ''bye''' }
    @{ Name = "backslashes"; Value = 'C:\path\to\"x"\' }
    @{ Name = "glob and separators"; Value = '* ; | & > < #' }
    @{ Name = "spaces and tabs"; Value = "  two  spaces`tand tab " }
    @{ Name = "non-ASCII"; Value = "caf$([char]0xe9) $([char]0x65e5)$([char]0x672c)" }
  ) {
    param($Name, $Value)
    $expression = Convert-GpAppImageValueToShellExpression -Value $Value
    Invoke-GpShExpression -Expression $expression | Should -BeExactly $Value
  }

  It "expands each documented placeholder to its AppRun variable" -Skip:$IsWindows {
    $value = '{@installRoot}|{@appRoot}|{@runtimeRoot}|{@metadataRoot}|{@userRuntimeDir}'
    $expression = Convert-GpAppImageValueToShellExpression -Value $value
    Invoke-GpShExpression -Expression $expression |
      Should -BeExactly '/appdir|/appdir/app|/appdir/runtime|/appdir/metadata|/run/user/1/app-1'
  }

  It "expands a placeholder next to hostile text without un-escaping it" -Skip:$IsWindows {
    $expression = Convert-GpAppImageValueToShellExpression -Value '{@appRoot}/$(id)/"x"'
    Invoke-GpShExpression -Expression $expression | Should -BeExactly '/appdir/app/$(id)/"x"'
  }

  It "keeps text that looks like the internal placeholder literal" -Skip:$IsWindows {
    $value = '__GP_TOKEN_0__ and __GP_TOKEN_4__'
    $expression = Convert-GpAppImageValueToShellExpression -Value $value
    Invoke-GpShExpression -Expression $expression | Should -BeExactly $value
  }

  It "hands defaults write the exact GNUstep literal of a quoted string default" -Skip:$IsWindows {
    # AppRun runs: defaults write <domain> <key> <this expression>. The tool
    # must receive the literal unchanged, or a quote in the value breaks it.
    $entry = [pscustomobject]@{ Key = "K"; Type = "string"; Value = 'say "hi" in C:\dir\' }
    $literal = Convert-GpPackagedDefaultToGnustepLiteral -Entry $entry
    $literal | Should -BeExactly '"say \"hi\" in C:\\dir\\"'
    $expression = Convert-GpAppImageValueToShellExpression -Value $literal
    Invoke-GpShExpression -Expression $expression | Should -BeExactly $literal
  }

  It "turns a null or empty value into an empty string" -Skip:$IsWindows {
    foreach ($value in @($null, "")) {
      $expression = Convert-GpAppImageValueToShellExpression -Value $value
      $expression | Should -BeExactly '""'
      Invoke-GpShExpression -Expression $expression | Should -BeExactly ""
    }
  }

  It "escapes an empty string for a double-quoted word without failing" {
    Escape-GpShDoubleQuotedLiteral -Value "" | Should -BeExactly ""
  }

  It "doubles a backslash once, not twice" {
    Escape-GpShDoubleQuotedLiteral -Value 'a\b' | Should -BeExactly 'a\\b'
  }
}

# Convert-GpPackagedDefaultToGnustepLiteral is defined in both backends: the
# MSI launcher and the AppImage AppRun each seed packaged defaults with it. The
# two copies must agree on every type the MSI supports.
Describe "Packaged defaults: MSI and AppImage write the same GNUstep literals" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\\.."))
    . (Join-Path $script:repoRoot "scripts\\lib\\core.ps1")
    . (Join-Path $script:repoRoot "backends\\msi\\lib\\msi.ps1")
    $script:msiLiteral = ${function:Convert-GpPackagedDefaultToGnustepLiteral}
    . (Join-Path $script:repoRoot "backends\\appimage\\lib\\appimage.ps1")
    $script:appImageLiteral = ${function:Convert-GpPackagedDefaultToGnustepLiteral}
  }

  It "agrees for <Type> <Label>" -TestCases @(
    @{ Type = "string"; Label = "plain"; Value = "Adwaita"; Expected = '"Adwaita"' }
    @{ Type = "string"; Label = "quotes and backslashes"; Value = 'a"b\c'; Expected = '"a\"b\\c"' }
    @{ Type = "bool"; Label = "true"; Value = $true; Expected = "YES" }
    @{ Type = "bool"; Label = "false"; Value = $false; Expected = "NO" }
    @{ Type = "integer"; Label = "negative"; Value = -42; Expected = "-42" }
    @{ Type = "number"; Label = "decimal"; Value = 1.5; Expected = "1.5" }
  ) {
    param($Type, $Label, $Value, $Expected)
    $entry = [pscustomobject]@{ Key = "K"; Type = $Type; Value = $Value }
    & $script:msiLiteral -Entry $entry | Should -BeExactly $Expected
    & $script:appImageLiteral -Entry $entry | Should -BeExactly $Expected
  }

  It "writes a number with a dot whatever the current culture" {
    $saved = [System.Globalization.CultureInfo]::CurrentCulture
    try {
      [System.Globalization.CultureInfo]::CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo("de-DE")
      $entry = [pscustomobject]@{ Key = "K"; Type = "number"; Value = 2.25 }
      & $script:msiLiteral -Entry $entry | Should -BeExactly "2.25"
      & $script:appImageLiteral -Entry $entry | Should -BeExactly "2.25"
    } finally {
      [System.Globalization.CultureInfo]::CurrentCulture = $saved
    }
  }

  It "AppImage alone writes stringArray, which only its key bindings produce" {
    $entry = [pscustomobject]@{ Key = "GSKeyBindingsFiles"; Type = "stringArray"; Value = [string[]]@("DefaultKeyBindings", 'my "keys"') }
    & $script:appImageLiteral -Entry $entry | Should -BeExactly '("DefaultKeyBindings", "my \"keys\"")'
    { & $script:msiLiteral -Entry $entry } | Should -Throw -ExpectedMessage "*MSI launcher seeding*"
  }
}
