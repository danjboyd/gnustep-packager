Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# integrations.urlSchemes: links the app opens, registered by the MSI and
# declared in the AppImage's desktop entry.
Describe "URL schemes" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\.."))
    . (Join-Path $script:repoRoot "scripts/lib/core.ps1")
    . (Join-Path $script:repoRoot "backends/msi/lib/msi.ps1")
    . (Join-Path $script:repoRoot "backends/appimage/lib/appimage.ps1")

    function Get-GpTestSchemes([object[]]$Schemes) {
      return @(Get-GpUrlSchemes -Manifest @{ integrations = @{ urlSchemes = $Schemes } })
    }
    function Get-GpTestMimeEntries([hashtable]$Integrations) {
      return @(Get-GpAppImageMimeEntries -Context ([pscustomobject]@{ Manifest = @{ integrations = $Integrations } }) -Config ([pscustomobject]@{ PackageName = "Sample" }))
    }
  }

  It "reads schemes in lower case, once each, and none by default" {
    $schemes = Get-GpTestSchemes @(@{ scheme = "My-App"; description = "MyApp link" }, @{ scheme = "my-app" })
    @($schemes).Count | Should -Be 1
    $schemes[0].Scheme | Should -BeExactly "my-app"
    $schemes[0].Description | Should -Be "MyApp link"
    @(Get-GpUrlSchemes -Manifest @{ integrations = @{} }).Count | Should -Be 0
    @(Get-GpTestSchemes @()).Count | Should -Be 0
  }

  It "refuses <scheme>" -ForEach @(
    @{ scheme = "http" }, @{ scheme = "HTTPS" }, @{ scheme = "file" }, @{ scheme = "exefile" }, @{ scheme = "c" },
    @{ scheme = "my app" }, @{ scheme = "myapp://" }, @{ scheme = "a\b" }, @{ scheme = "" }, @{ scheme = "my;app" }
  ) {
    { Get-GpTestSchemes @(@{ scheme = $scheme }) } | Should -Throw "integrations.urlSchemes:*"
  }

  It "registers the scheme in the MSI under <root> for <scope>" -ForEach @(
    @{ scope = "perUser"; root = "HKCU" }, @{ scope = "perMachine"; root = "HKLM" }
  ) {
    $registration = Get-GpMsiUrlSchemeRegistration -Config ([pscustomobject]@{
      InstallScope = $scope; ProductName = "Sample"; LauncherFileName = "Sample.exe"
      UrlSchemes = Get-GpTestSchemes @(@{ scheme = "my-app"; description = "A [link] & more" }, @{ scheme = "other" })
    })
    $component = ([xml]$registration.RegistrationXml).DirectoryRef.Component
    $values = @($component.RegistryValue)
    @($values | ForEach-Object { $_.Root } | Select-Object -Unique) | Should -Be @($root)
    @($values | Where-Object { $_.GetAttribute("KeyPath") -eq "yes" }).Count | Should -Be 1
    $values[0].Key | Should -Be "Software\Classes\my-app"
    $values[0].Value | Should -Be "URL:A [\[]link[\]] & more"
    $values[1].Name | Should -Be "URL Protocol"
    $values[1].Value | Should -Be ""
    $values[3].Key | Should -Be "Software\Classes\my-app\shell\open\command"
    $values[3].Value | Should -Be '"[INSTALLDIR]Sample.exe" "%1"'
    $values[4].Value | Should -Be "URL:Sample"
    $registration.ComponentRefXml | Should -Match $component.Id
  }

  It "adds nothing to an MSI without schemes, and the template has both places" {
    (Get-GpMsiUrlSchemeRegistration -Config ([pscustomobject]@{ UrlSchemes = @() })).RegistrationXml | Should -Be ""
    $template = Get-Content -Raw -LiteralPath (Join-Path $script:repoRoot "backends/msi/assets/Product.wxs.template")
    $template | Should -Match "__URL_SCHEME_REGISTRATION__"
    $template | Should -Match "__URL_SCHEME_COMPONENT_REF__"
  }

  It "declares the scheme in the desktop entry but not as a file type" {
    $entries = Get-GpTestMimeEntries @{ urlSchemes = @(@{ scheme = "my-app" }) }
    Get-GpAppImageDesktopMimeTypes -MimeEntries $entries | Should -Be @("x-scheme-handler/my-app")
    @($entries | Where-Object { $_.Generated }).Count | Should -Be 0
    Get-GpAppImageExecFieldCode -MimeEntries $entries | Should -BeExactly "%u"

    $files = @(@{ kind = "extension"; value = "txt" })
    Get-GpAppImageExecFieldCode -MimeEntries (Get-GpTestMimeEntries @{ fileAssociations = $files }) | Should -BeExactly "%F"
    Get-GpAppImageExecFieldCode -MimeEntries (Get-GpTestMimeEntries @{ fileAssociations = $files; urlSchemes = @(@{ scheme = "my-app" }) }) | Should -BeExactly "%U"
    Get-GpAppImageExecFieldCode -MimeEntries @() | Should -Be ""
  }

  It "turns file URLs into paths in <shell> and leaves the app's URLs alone" -Skip:(-not $IsLinux) -ForEach @(@{ shell = "sh" }, @{ shell = "bash" }) {
    $script = (@("set -eu") + @(Get-GpAppImageFileUrlLines) + @('printf ''%s\n'' "$@"')) -join "`n"
    $output = @(& $shell -c $script $shell "file:///tmp/a%20b%25%C3%A9%5Cn.txt" "file://localhost/x" "my-app://chat/a%20b" "-Key" "/tmp/50%.txt" "file:///bad%zz%" "file://host/x")
    $output | Should -Be @("/tmp/a b%é\n.txt", "/x", "my-app://chat/a%20b", "-Key", "/tmp/50%.txt", "/bad%zz%", "file://host/x")
  }

  It "accepts urlSchemes in the manifest schema" {
    $schema = Get-Content -Raw -LiteralPath (Join-Path $script:repoRoot "schemas/gnustep-packager.schema.json") | ConvertFrom-Json
    $item = $schema.properties.integrations.properties.urlSchemes.items
    $item.required | Should -Be @("scheme")
    "my-app" | Should -Match $item.properties.scheme.pattern
  }
}
