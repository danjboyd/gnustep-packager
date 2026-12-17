Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# The MSI's formatVersion 2 theme report and the defaults.store descriptor both
# reports carry (docs/msi-theme-metadata.md, phase 1). Plain directories only:
# no WiX, no install.
Describe "MSI theme metadata" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\.."))
    . (Join-Path $script:repoRoot "scripts/lib/core.ps1")
    . (Join-Path $script:repoRoot "backends/msi/lib/msi.ps1")

    function New-GpTestFile([string]$Path, [string]$Text) {
      New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
      [System.IO.File]::WriteAllText($Path, $Text)
    }
    function New-GpTestTheme([string]$ThemesDir, [string]$Name, [string]$BundleId) {
      $bundle = Join-Path $ThemesDir "$Name.theme"
      New-GpTestFile -Path (Join-Path $bundle "$Name.dll") -Text "not really a DLL"
      New-GpTestFile -Path (Join-Path $bundle "Resources/Info-gnustep.plist") -Text ("{{ CFBundleIdentifier = {0}; NSExecutable = {1}; }}" -f $BundleId, $Name)
      return $bundle
    }
  }

  BeforeEach {
    $script:root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-msi-theme-meta-" + [guid]::NewGuid().ToString("N"))
    # Shaped like an MSI install tree: the stage's app/, runtime/ and metadata/ at INSTALLDIR.
    $script:install = Join-Path $script:root "install"
    $script:themes = Join-Path $script:install "runtime/lib/GNUstep/Themes"
    New-GpTestFile -Path (Join-Path $script:install "app/Foo.app/Foo.exe") -Text "app"
    New-GpTestFile -Path (Join-Path $script:install "app/Foo.app/Resources/Info-gnustep.plist") -Text "{ CFBundleIdentifier = org.example.Foo; NSExecutable = Foo; }"
  }

  AfterEach {
    Remove-Item -Recurse -Force -LiteralPath $script:root -ErrorAction SilentlyContinue
  }

  Context "defaults.store" {
    It "reads a files store verbatim from GNUstep.conf, and says whether it's relative" {
      $store = Get-GpDefaultsStoreDescriptor -GnustepConfText "# conf`nGNUSTEP_USER_DIR=GNUstep`nGNUSTEP_USER_DEFAULTS_DIR=GNUstep/Defaults`n"
      $store["kind"] | Should -Be "files"
      $store["source"] | Should -Be "GNUstep.conf"
      $store["userDefaultsDir"] | Should -Be "GNUstep/Defaults"
      $store["relative"] | Should -BeTrue
      $store.Contains("verified") | Should -BeFalse

      $absolute = Get-GpDefaultsStoreDescriptor -GnustepConfText "GNUSTEP_USER_DEFAULTS_DIR=`"C:/ProgramData/Defaults`"`r`n"
      $absolute["userDefaultsDir"] | Should -Be "C:/ProgramData/Defaults"
      $absolute["relative"] | Should -BeFalse
      (Get-GpDefaultsStoreDescriptor -GnustepConfText "GNUSTEP_USER_DEFAULTS_DIR=/var/defaults")["relative"] | Should -BeFalse
    }

    It "names the registry only for :REGISTRY:, and says unknown when the conf doesn't set it" {
      $registry = Get-GpDefaultsStoreDescriptor -GnustepConfText "GNUSTEP_USER_DEFAULTS_DIR=:REGISTRY:"
      $registry["kind"] | Should -Be "registry"
      $registry["userDefaultsDir"] | Should -BeNullOrEmpty

      foreach ($text in @($null, "", "GNUSTEP_USER_DIR=GNUstep", "#GNUSTEP_USER_DEFAULTS_DIR=GNUstep/Defaults")) {
        $unknown = Get-GpDefaultsStoreDescriptor -GnustepConfText $text
        $unknown["kind"] | Should -Be "unknown"
        $unknown["source"] | Should -Be "build-default"
      }
    }

    It "finds the MSYS2-style runtime GNUstep.conf, else a single one, else none" {
      Get-GpMsiPayloadGnustepConfText -InstallRoot $script:install | Should -BeNullOrEmpty
      New-GpTestFile -Path (Join-Path $script:install "other/etc/GNUstep/GNUstep.conf") -Text "GNUSTEP_USER_DEFAULTS_DIR=Elsewhere"
      Get-GpMsiPayloadGnustepConfText -InstallRoot $script:install | Should -Match "Elsewhere"
      New-GpTestFile -Path (Join-Path $script:install "third/etc/GNUstep/GNUstep.conf") -Text "GNUSTEP_USER_DEFAULTS_DIR=Third"
      Get-GpMsiPayloadGnustepConfText -InstallRoot $script:install | Should -BeNullOrEmpty
      New-GpTestFile -Path (Join-Path $script:install "runtime/etc/GNUstep/GNUstep.conf") -Text "GNUSTEP_USER_DEFAULTS_DIR=GNUstep/Defaults"
      Get-GpMsiPayloadGnustepConfText -InstallRoot $script:install | Should -Match "GNUstep/Defaults"
    }
  }

  Context "the MSI report" {
    It "uses INSTALLDIR-relative forward-slash paths and the msi backend" {
      New-GpTestTheme -ThemesDir $script:themes -Name "WinUITheme" -BundleId "org.gnustep.WinUITheme" | Out-Null
      New-GpTestTheme -ThemesDir $script:themes -Name "Extra" -BundleId "org.example.Extra" | Out-Null
      $v1 = [ordered]@{
        formatVersion = 1
        themes = @([ordered]@{
          name = "WinUITheme"; source = [ordered]@{ repo = "https://example.invalid/winuitheme.git"; resolvedCommit = "72f2a10" }
          required = $true; default = $true; backend = "msi"; stagedPath = "runtime/lib/GNUstep/Themes/WinUITheme.theme"
        })
      }
      $defaults = [pscustomobject]@{ Domain = "org.example.Foo"; Entries = @([pscustomobject]@{ Key = "GSTheme"; Value = "WinUITheme" }) }
      $report = New-GpThemeReport -PayloadRoot $script:install -ExistingReport $v1 `
        -Package ([ordered]@{ id = "org.example.Foo"; name = "Foo"; version = "1.0.0" }) -EntryRelativePath "app/Foo.app/Foo.exe" `
        -AppDefaults $defaults -LaunchEnvironment @{} -GnustepConfig $null -PayloadPrefix "" -Backend "msi" `
        -GnustepConfText "GNUSTEP_USER_DEFAULTS_DIR=GNUstep/Defaults"

      $report["formatVersion"] | Should -Be 2
      $report["app"]["runtimeDomainHint"] | Should -Be "org.example.Foo"
      $report["defaults"]["seedDomain"] | Should -Be "org.example.Foo"
      $report["defaults"]["seedDomainMatchesRuntimeHint"] | Should -BeTrue
      $report["defaults"]["store"]["kind"] | Should -Be "files"
      $report["defaults"]["store"]["userDefaultsDir"] | Should -Be "GNUstep/Defaults"

      $win = @($report["themes"] | Where-Object { $_["name"] -eq "WinUITheme" })[0]
      $win["origin"] | Should -Be "themeInputs"
      $win["bundleId"] | Should -Be "org.gnustep.WinUITheme"
      $win["installation"]["bundledPath"] | Should -Be "runtime/lib/GNUstep/Themes/WinUITheme.theme"
      $extra = @($report["themes"] | Where-Object { $_["name"] -eq "Extra" })[0]
      $extra["origin"] | Should -Be "stage"
      $extra["backend"] | Should -Be "msi"
      $extra["stagedPath"] | Should -Be "runtime/lib/GNUstep/Themes/Extra.theme"

      foreach ($theme in @($report["themes"])) {
        $path = [string]$theme["installation"]["bundledPath"]
        $path | Should -Not -Match '\\'
        $path | Should -Not -Match '^(/|[A-Za-z]:)'
        $path | Should -Not -Match '(^|/)\.\.(/|$)'
      }
    }

    It "returns no report for a payload without themes" {
      New-GpThemeReport -PayloadRoot $script:install -ExistingReport $null -Package ([ordered]@{ id = "x"; name = "x"; version = "1" }) `
        -EntryRelativePath "app/Foo.app/Foo.exe" -PayloadPrefix "" -Backend "msi" | Should -BeNullOrEmpty
    }

    It "keeps the AppImage report's usr/ paths and adds the same store field" {
      $appDir = Join-Path $script:root "AppDir"
      New-GpTestFile -Path (Join-Path $appDir "usr/app/Foo.app/Foo") -Text "app"
      New-GpTestTheme -ThemesDir (Join-Path $appDir "usr/GNUstep/System/Library/Themes") -Name "Adwaita" -BundleId "org.gnustep.Adwaita" | Out-Null
      $report = New-GpAppImageThemeReport -PayloadRoot $appDir -ExistingReport $null -Package ([ordered]@{ id = "x"; name = "x"; version = "1" }) `
        -EntryRelativePath "app/Foo.app/Foo" -GnustepConfText "GNUSTEP_USER_DEFAULTS_DIR=GNUstep/Defaults"
      $report["themes"][0]["installation"]["bundledPath"] | Should -Be "usr/GNUstep/System/Library/Themes/Adwaita.theme"
      $report["themes"][0]["backend"] | Should -Be "appimage"
      @($report["defaults"]["store"].Keys) | Should -Be @("kind", "source", "userDefaultsDir", "relative")
    }
  }

  Context "the defaults store check (validation)" {
    BeforeEach {
      $script:savedGha = $env:GITHUB_ACTIONS
      $script:savedHomeDrive = $env:HOMEDRIVE
      $script:savedHomePath = $env:HOMEPATH
      $script:savedProfile = $env:USERPROFILE
      # A private stand-in home: nothing here touches the real user's defaults.
      $script:fakeHome = Join-Path $script:root "home"
      New-Item -ItemType Directory -Force -Path $script:fakeHome | Out-Null
      $env:HOMEDRIVE = $null; $env:HOMEPATH = $null; $env:USERPROFILE = $script:fakeHome

      $script:artifact = Join-Path $script:root "Foo-1.0.0.msi"
      New-GpTestFile -Path $script:artifact -Text "not really an MSI"
      $script:metadataPath = Join-Path $script:root "Foo-1.0.0.metadata.json"
      New-GpTestFile -Path $script:metadataPath -Text '{ "package": { "id": "org.example.Foo" } }'
      $script:config = [pscustomobject]@{ MetadataRootRelative = "metadata"; ArtifactPlan = [pscustomobject]@{ ArtifactPath = $script:artifact } }

      function script:Set-GpTestReport($Store) {
        $report = [ordered]@{
          formatVersion = 2
          defaults = [ordered]@{ seedDomain = "org.example.Foo"; seeds = @([ordered]@{ key = "GSTheme"; value = "WinUITheme" }); store = $Store }
        }
        New-GpTestFile -Path (Join-Path $script:install "metadata/gnustep-packager-theme-report.json") -Text ($report | ConvertTo-Json -Depth 6)
      }
    }
    AfterEach {
      $env:GITHUB_ACTIONS = $script:savedGha
      $env:HOMEDRIVE = $script:savedHomeDrive; $env:HOMEPATH = $script:savedHomePath; $env:USERPROFILE = $script:savedProfile
    }

    It "is skipped off a hosted runner and leaves metadata.json alone" {
      $env:GITHUB_ACTIONS = $null
      Set-GpTestReport ([ordered]@{ kind = "files"; source = "GNUstep.conf"; userDefaultsDir = "GNUstep/Defaults"; relative = $true })
      Test-GpMsiDefaultsStoreSeed -Config $script:config -InstallPath $script:install | Should -BeNullOrEmpty
      (Get-Content -Raw $script:metadataPath | ConvertFrom-Json -AsHashtable).Contains("themeDefaultsStore") | Should -BeFalse
    }

    It "records a seed found in a relative files store, tied to the artifact's sha256" {
      $env:GITHUB_ACTIONS = "true"
      Set-GpTestReport ([ordered]@{ kind = "files"; source = "GNUstep.conf"; userDefaultsDir = "GNUstep/Defaults"; relative = $true })
      New-GpTestFile -Path (Join-Path $script:fakeHome "GNUstep/Defaults/org.example.Foo.plist") -Text "{ GSTheme = WinUITheme; }"
      $record = Test-GpMsiDefaultsStoreSeed -Config $script:config -InstallPath $script:install
      $record["verified"] | Should -BeTrue
      $record["configuredPath"] | Should -Be "GNUstep/Defaults"
      $record["foundPath"] | Should -Match "GNUstep/Defaults/org\.example\.Foo\.plist$"
      $record["sha256"] | Should -Be (Get-FileHash -Algorithm SHA256 -LiteralPath $script:artifact).Hash.ToLowerInvariant()
      $written = Get-Content -Raw $script:metadataPath | ConvertFrom-Json -AsHashtable
      $written["package"]["id"] | Should -Be "org.example.Foo"
      $written["themeDefaultsStore"]["verified"] | Should -BeTrue
      @($written["themeDefaultsStore"].Keys) | Should -Be @("kind", "configuredPath", "foundPath", "verified", "checkedBy", "sha256")
    }

    It "records verified=false and warns, without failing, when the seed isn't in the named store" {
      $env:GITHUB_ACTIONS = "true"
      Set-GpTestReport ([ordered]@{ kind = "files"; source = "GNUstep.conf"; userDefaultsDir = "GNUstep/Defaults"; relative = $true })
      New-GpTestFile -Path (Join-Path $script:fakeHome "GNUstep/Defaults/org.example.Foo.plist") -Text "{ GSTheme = Other; }"
      $record = Test-GpMsiDefaultsStoreSeed -Config $script:config -InstallPath $script:install 6>$null
      $record["verified"] | Should -BeFalse
      $record["foundPath"] | Should -BeNullOrEmpty
    }

    It "never calls an unknown store verified, even when the seed is where GNUstep usually puts it" {
      $env:GITHUB_ACTIONS = "true"
      Set-GpTestReport ([ordered]@{ kind = "unknown"; source = "build-default"; userDefaultsDir = $null; relative = $null })
      New-GpTestFile -Path (Join-Path $script:fakeHome "GNUstep/Defaults/org.example.Foo.plist") -Text "{ GSTheme = WinUITheme; }"
      $record = Test-GpMsiDefaultsStoreSeed -Config $script:config -InstallPath $script:install
      $record["verified"] | Should -BeFalse
      $record["foundPath"] | Should -Not -BeNullOrEmpty
    }

    It "has nothing to check without a GSTheme seed" {
      $env:GITHUB_ACTIONS = "true"
      $report = [ordered]@{ formatVersion = 2; defaults = [ordered]@{ seedDomain = "org.example.Foo"; seeds = @(); store = [ordered]@{ kind = "files"; userDefaultsDir = "GNUstep/Defaults"; relative = $true } } }
      New-GpTestFile -Path (Join-Path $script:install "metadata/gnustep-packager-theme-report.json") -Text ($report | ConvertTo-Json -Depth 6)
      Test-GpMsiDefaultsStoreSeed -Config $script:config -InstallPath $script:install | Should -BeNullOrEmpty
    }
  }

  It "wires the report into the MSI install tree before WiX" {
    $msi = Get-Content -Raw -LiteralPath (Join-Path $script:repoRoot "backends/msi/lib/msi.ps1")
    $msi | Should -Match '\$themeReportPath = Write-GpMsiThemeReport -Context \$Context -InstallRoot \$WorkPaths\.InstallRoot'
    $msi | Should -Match 'ThemeReportPath = \$themeReportPath'
    $msi | Should -Match 'Test-GpMsiDefaultsStoreSeed -Config \$config -InstallPath \$installPath'
  }
}
