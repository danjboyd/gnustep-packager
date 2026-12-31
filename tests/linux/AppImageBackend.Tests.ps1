Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Describe "AppImage backend" {
  BeforeAll {
    function Assert-GpEqual {
      param(
        [object]$Actual,
        [object]$Expected,
        [string]$Message
      )

      if ($Actual -is [System.Array] -or $Expected -is [System.Array]) {
        $actualJson = ConvertTo-Json @($Actual) -Compress
        $expectedJson = ConvertTo-Json @($Expected) -Compress
        if ($actualJson -ne $expectedJson) {
          throw "$Message Expected: $expectedJson Actual: $actualJson"
        }
        return
      }

      if ($Actual -ne $Expected) {
        throw "$Message Expected: $Expected Actual: $Actual"
      }
    }

    function Assert-GpTrue {
      param(
        [bool]$Condition,
        [string]$Message
      )

      if (-not $Condition) {
        throw $Message
      }
    }

    function Assert-GpMatch {
      param(
        [string]$Actual,
        [string]$Pattern,
        [string]$Message
      )

      if ($Actual -notmatch $Pattern) {
        throw "$Message Pattern: $Pattern Actual: $Actual"
      }
    }

    function New-GpSiblingManifest {
      param(
        [Parameter(Mandatory = $true)]
        [scriptblock]$Customize
      )

      $manifest = Get-GpJsonFile -Path $script:manifestPath
      & $Customize $manifest

      $manifestDirectory = Split-Path -Parent $script:manifestPath
      $tempManifestPath = Join-Path $manifestDirectory ("pester-appimage-" + [guid]::NewGuid().ToString("N") + ".json")
      $manifest | ConvertTo-Json -Depth 20 | Set-Content -Path $tempManifestPath -Encoding utf8
      return $tempManifestPath
    }

    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\\.."))
    $script:manifestPath = Join-Path $script:repoRoot "examples/sample-linux/package.manifest.json"
    $script:toolScript = Join-Path $script:repoRoot "scripts\\gnustep-packager.ps1"

    . (Join-Path $script:repoRoot "scripts\\lib\\core.ps1")
    . (Join-Path $script:repoRoot "backends\\appimage\\lib\\appimage.ps1")

    & $script:toolScript -Command build -Manifest $script:manifestPath
    & $script:toolScript -Command stage -Manifest $script:manifestPath

    $script:packageContext = Get-GpManifestContext -Path $script:manifestPath
    $script:packageConfig = Get-GpAppImageConfig -Context $script:packageContext
    $script:packageLogPath = Join-Path $script:packageConfig.OutputPaths.LogRoot "pester-appimage-package.log"
    $script:packageResult = Invoke-GpAppImagePackage -Context $script:packageContext -LogPath $script:packageLogPath
    $script:validationLogPath = Join-Path $script:packageConfig.OutputPaths.ValidationRoot "pester-appimage-validate.log"
    $script:validationResult = Invoke-GpAppImageValidation -Context $script:packageContext -RunSmoke -LogPath $script:validationLogPath
    $script:launchOnlySmokeLogText = Get-Content -Raw -Path $script:validationResult.SmokeLog
  }

  Context "Manifest resolution" {
    It "refuses a smoke launch that would use the real GNUstep home" {
    $realHome = "/home/someone"
    { Assert-GpAppImageSmokeHomeIsolated -Environment @{} -RealHome $realHome } | Should -Throw "*without GNUSTEP_HOME*"
    { Assert-GpAppImageSmokeHomeIsolated -Environment @{ GNUSTEP_HOME = "/home/someone/" } -RealHome $realHome } | Should -Throw "*real home*"
    { Assert-GpAppImageSmokeHomeIsolated -Environment @{ GNUSTEP_HOME = "/home/someone/proj/dist/validation/smoke-env/home" } -RealHome $realHome } | Should -Not -Throw
    { Assert-GpAppImageSmokeHomeIsolated -Environment @{ GNUSTEP_HOME = "/tmp/smoke-home" } } | Should -Not -Throw
  }

  It "refuses to start the isolated GUI runner on anything the sandbox would hide" {
    $script = Join-Path $script:repoRoot "scripts/run-gui-isolated.sh"
    $realHome = (& getent passwd (& id -u)) -split ':' | Select-Object -Index 5
    $output = & bash $script --seconds 1 -- (Join-Path $realHome "program-under-home") 2>&1
    if ($LASTEXITCODE -eq 69) {
      Set-ItResult -Skipped -Because "bwrap, xvfb-run or dbus-run-session isn't installed: $output"
      return
    }
    $LASTEXITCODE | Should -Be 64
    ([string]$output) | Should -Match "Refusing to run"
    $source = Get-Content -Raw -Path $script
    $source | Should -Match '--bind "\$scratch_home" "\$real_home"'
    $source | Should -Match 'setenv GNUSTEP_HOME'
    $source | Should -Match '--setenv TEMP "\$private_tmp" --setenv TMP "\$private_tmp"'
  }

  It "gives the isolated GUI runner's display a window manager when openbox is installed" {
    $runner = Join-Path $script:repoRoot "scripts/run-gui-isolated.sh"
    $probe = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-wm-probe-" + [guid]::NewGuid().ToString("N") + ".sh")
    try {
      Set-Content -Path $probe -Value @('#!/bin/sh', 'xprop -root _NET_SUPPORTING_WM_CHECK')
      & chmod 700 $probe
      $output = [string](& bash $runner --seconds 20 -- $probe 2>&1)
      if ($LASTEXITCODE -eq 69 -or $null -eq (Get-Command xprop -ErrorAction SilentlyContinue) -or $output -match "bwrap: ") {
        Set-ItResult -Skipped -Because "the runner's tools or its sandbox aren't available: $output"
        return
      }
      if ($null -eq (Get-Command openbox -ErrorAction SilentlyContinue)) {
        $output | Should -Match "no window manager on this display"
      } else {
        $output | Should -Match "window id"
        $output | Should -Not -Match "no window manager"
      }
    } finally {
      Remove-Item -Force -ErrorAction SilentlyContinue $probe
    }
  }

  It "resolves enabled backend and artifact naming defaults" {
      $context = Get-GpManifestContext -Path $script:manifestPath
      $config = Get-GpAppImageConfig -Context $context

      Assert-GpEqual -Actual @(Get-GpEnabledBackends -Manifest $context.Manifest) -Expected @("appimage") -Message "Linux fixture should only enable the AppImage backend."
      Assert-GpEqual -Actual $config.ArtifactPlan.ArtifactName -Expected "SampleGNUstepLinuxApp-0.1.0-$(Get-GpHostArchitecture).AppImage" -Message "AppImage artifact name should use the default naming pattern."
      Assert-GpEqual -Actual $config.DesktopEntryName -Expected "sample-gnustep-linux.desktop" -Message "AppImage desktop entry name should come from the manifest."
      Assert-GpEqual -Actual $config.Smoke.Mode -Expected "launch-only" -Message "Linux fixture should default to launch-only AppImage smoke validation."
    }

    It "keeps the shared launch contract backend-neutral" {
      $launch = Get-GpLaunchContract -Context $script:packageContext

      Assert-GpEqual -Actual $launch.EntryRelativePath -Expected "app/SampleGNUstepLinuxApp.app/SampleGNUstepLinuxApp" -Message "Launch contract should describe the staged entry path."
      Assert-GpEqual -Actual @($launch.PathPrepend) -Expected @("runtime/bin") -Message "GUI profile should still feed the shared PATH contract on Linux."
      Assert-GpEqual -Actual $launch.Environment["GSTheme"]["policy"] -Expected "ifUnset" -Message "Launch contract should preserve conditional environment defaults on Linux too."
    }

    It "normalizes packaged app-domain defaults for AppImage rendering" {
      $packagedDefaults = Get-GpPackagedDefaults -Manifest $script:packageContext.Manifest

      Assert-GpEqual -Actual $packagedDefaults.AppDomain.Domain -Expected "com.example.SampleGNUstepLinuxApp" -Message "App-domain defaults should default to package.id on Linux too."
      Assert-GpEqual -Actual @($packagedDefaults.AppDomain.Entries | ForEach-Object { $_.Type }) -Expected @("bool", "integer", "string") -Message "App-domain defaults should preserve scalar types for AppImage rendering."
    }
  }

  Context "Copying the stage" {
    It "keeps symbolic links within the stage, replaces those that leave it, and counts each library once" {
      $root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-appimage-links-" + [guid]::NewGuid().ToString("N"))
      $stage = Join-Path $root "stage"
      $libraries = Join-Path $stage "runtime/lib"
      $outside = Join-Path $root "outside"
      $usrRoot = Join-Path $root "AppDir/usr"
      New-Item -ItemType Directory -Force -Path $libraries, $outside, $usrRoot | Out-Null
      try {
        $bytes = [byte[]]::new(1MB)
        [System.IO.File]::WriteAllBytes((Join-Path $libraries "libgnustep-gui.so.0.32.0"), $bytes)
        New-Item -ItemType SymbolicLink -Path (Join-Path $libraries "libgnustep-gui.so.0") -Target "libgnustep-gui.so.0.32.0" | Out-Null
        New-Item -ItemType SymbolicLink -Path (Join-Path $libraries "libgnustep-gui.so") -Target "libgnustep-gui.so.0" | Out-Null
        Set-Content -Path (Join-Path $outside "host.conf") -Value "from the build host"
        New-Item -ItemType SymbolicLink -Path (Join-Path $libraries "host-absolute.conf") -Target (Join-Path $outside "host.conf") | Out-Null
        New-Item -ItemType SymbolicLink -Path (Join-Path $libraries "host-relative.conf") -Target "../../../outside/host.conf" | Out-Null

        $destination = Copy-GpRelativeStagePathToAppDir -StageRoot $stage -RelativePath "runtime" -UsrRoot $usrRoot
        $copied = Join-Path $destination "lib"

        foreach ($case in @(@{ Name = "libgnustep-gui.so.0"; Target = "libgnustep-gui.so.0.32.0" }, @{ Name = "libgnustep-gui.so"; Target = "libgnustep-gui.so.0" })) {
          $item = Get-Item -LiteralPath (Join-Path $copied $case.Name) -Force
          Assert-GpEqual -Actual ([string]$item.LinkTarget) -Expected $case.Target -Message "$($case.Name) should stay a link to $($case.Target) in the AppDir."
        }
        foreach ($name in @("host-absolute.conf", "host-relative.conf")) {
          $item = Get-Item -LiteralPath (Join-Path $copied $name) -Force
          Assert-GpTrue -Condition ([string]::IsNullOrEmpty([string]$item.LinkTarget)) -Message "$name points outside the stage, so the AppDir should hold a copy, not the link."
          Assert-GpEqual -Actual (Get-Content -Raw -Path $item.FullName).Trim() -Expected "from the build host" -Message "$name should hold what it pointed to."
        }

        # The library is 1 MB; three names for it must not count three times.
        $policy = [pscustomobject]@{ ForbiddenFiles = [string[]]@(); MaxPayloadBytes = [long](1MB + 1KB) }
        $result = Test-GpPayloadPolicy -RootPath $usrRoot -Policy $policy
        Assert-GpEqual -Actual @($result.Issues).Count -Expected 0 -Message "The library should count once toward maxPayloadBytes. Issues: $([string]::Join('; ', @($result.Issues)))"
      } finally {
        Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
      }
    }
  }

  Context "Packaging" {
    It "emits the AppImage artifact and sidecars" {
      Assert-GpTrue -Condition (Test-Path $script:packageResult.ArtifactPath) -Message "AppImage artifact should be created."
      Assert-GpTrue -Condition (Test-Path $script:packageResult.MetadataPath) -Message "AppImage metadata sidecar should be written."
      Assert-GpTrue -Condition (Test-Path $script:packageResult.DiagnosticsPath) -Message "AppImage diagnostics sidecar should be written."
    }

    It "writes a provenance record that is safe to publish" {
      $provenancePath = $script:packageResult.ProvenancePath
      Assert-GpTrue -Condition (Test-Path $provenancePath) -Message "A provenance sidecar should be written beside the AppImage."
      Assert-GpMatch -Actual $provenancePath -Pattern "SampleGNUstepLinuxApp-0\.1\.0-$(Get-GpHostArchitecture)\.provenance\.json$" -Message "The provenance sidecar should be named after the artifact."

      $text = Get-Content -Raw -Path $provenancePath
      $provenance = Get-GpJsonFile -Path $provenancePath
      Assert-GpEqual -Actual $provenance["artifact"]["name"] -Expected "SampleGNUstepLinuxApp-0.1.0-$(Get-GpHostArchitecture).AppImage" -Message "The provenance should name the artifact, not its path."
      Assert-GpEqual -Actual $provenance["artifact"]["sha256"] -Expected (Get-GpFileSha256 -Path $script:packageResult.ArtifactPath) -Message "The provenance should carry the artifact's SHA-256."
      Assert-GpEqual -Actual $provenance["package"]["version"] -Expected "0.1.0" -Message "The provenance should carry the package version."
      Assert-GpMatch -Actual ([string]$provenance["launcherCommit"]) -Pattern '^[0-9a-f]{7,40}$' -Message "The provenance should name the launcher's commit."
      $entry = @($provenance["files"] | Where-Object { $_["role"] -eq "entry" })
      Assert-GpEqual -Actual $entry.Count -Expected 1 -Message "The provenance should record the launch entry."
      Assert-GpEqual -Actual $entry[0]["path"] -Expected "usr/app/SampleGNUstepLinuxApp.app/SampleGNUstepLinuxApp" -Message "File paths should be relative to the AppDir."
      foreach ($privatePath in @($script:repoRoot, $script:packageResult.AppDirRoot, [System.IO.Path]::GetTempPath().TrimEnd("/"))) {
        Assert-GpTrue -Condition (-not $text.Contains($privatePath)) -Message "The provenance should not contain the build machine path $privatePath."
      }
      if (Get-Command git -ErrorAction SilentlyContinue) {
        Assert-GpTrue -Condition ($provenance["packager"]["commit"] -match "^[0-9a-f]{40}$") -Message "The provenance should record the packager commit."
      }
    }

    It "builds an AppDir with launcher, desktop file, icon, and MIME metadata" {
      Assert-GpTrue -Condition (Test-Path $script:packageResult.AppRunPath) -Message "AppRun should be generated."
      Assert-GpTrue -Condition (Test-Path $script:packageResult.DesktopEntryPath) -Message "Desktop entry should be generated."
      Assert-GpTrue -Condition (Test-Path $script:packageResult.IconPath) -Message "AppImage icon should be copied into the AppDir."
      Assert-GpTrue -Condition (Test-Path $script:packageResult.DirIconPath) -Message ".DirIcon should be present at the AppDir root."
      Assert-GpTrue -Condition (Test-Path $script:packageResult.MimePackagePath) -Message "Generated MIME metadata should exist for extension associations."
      Assert-GpTrue -Condition (Test-Path $script:packageResult.NoticeReportPath) -Message "Notice report should be generated inside the AppDir."
    }

    It "renders conditional launch defaults into AppRun" {
      $appRunText = Get-Content -Raw -Path $script:packageResult.AppRunPath

      Assert-GpMatch -Actual $appRunText -Pattern 'if \[ -z "\$\{GSTheme\+x\}" \]; then' -Message "AppRun should only seed GSTheme when the user has not already set it."
      Assert-GpMatch -Actual $appRunText -Pattern 'export GSTheme="Adwaita"' -Message "AppRun should preserve the configured default theme value."
      Assert-GpMatch -Actual $appRunText -Pattern ([regex]::Escape('export XDG_DATA_DIRS="${RUNTIME_ROOT}/share:${GP_HOST_XDG_DATA_DIRS:-/usr/local/share:/usr/share}"')) -Message "AppRun should prepend packaged data dirs to the host's, with the XDG default when the host has none."
      Assert-GpMatch -Actual $appRunText -Pattern ([regex]::Escape('export GP_HOST_XDG_DATA_DIRS="${XDG_DATA_DIRS:-}"')) -Message "AppRun should remember the host's value at the first launch, so relaunches don't stack entries."
      Assert-GpMatch -Actual $appRunText -Pattern ([regex]::Escape('export GP_FIXTURE_SEARCH_PATH="${RUNTIME_ROOT}/lib${GP_HOST_GP_FIXTURE_SEARCH_PATH:+:${GP_HOST_GP_FIXTURE_SEARCH_PATH}}"')) -Message "AppRun should prepend to a host value only when there is one."
      Assert-GpMatch -Actual $appRunText -Pattern 'APP_DEFAULTS_TOOL="\$RUNTIME_ROOT/bin/defaults"' -Message "AppRun should look for a bundled defaults tool when app-domain defaults are declared."
      Assert-GpMatch -Actual $appRunText -Pattern 'read "com\.example\.SampleGNUstepLinuxApp" "GSTheme"' -Message "AppRun should seed GSTheme through GNUstep defaults as well as the env fallback."
      Assert-GpMatch -Actual $appRunText -Pattern 'write "com\.example\.SampleGNUstepLinuxApp" "GSTheme" "\\"Adwaita\\""' -Message "AppRun should serialize the packaged theme as a GNUstep defaults write."
      Assert-GpMatch -Actual $appRunText -Pattern 'read "com\.example\.SampleGNUstepLinuxApp" "SampleFirstRunComplete"' -Message "AppRun should seed the configured defaults domain."
      Assert-GpMatch -Actual $appRunText -Pattern 'write "com\.example\.SampleGNUstepLinuxApp" "SamplePreferredWidth" "800"' -Message "AppRun should serialize integer app-domain defaults."
      Assert-GpMatch -Actual $appRunText -Pattern 'write "com\.example\.SampleGNUstepLinuxApp" "SampleWelcomeText" "\\"Packaged sample\\""' -Message "AppRun should serialize string app-domain defaults as GNUstep literals."
    }

    It "writes a relocatable GNUstep.conf that points into the bundled runtime" {
      Assert-GpTrue -Condition (Test-Path $script:packageResult.GnustepConfigPath) -Message "The AppDir should carry a GNUstep.conf."
      Assert-GpTrue -Condition (Test-Path $script:packageResult.GnustepThemedConfigPath) -Message "A default theme should add a second GNUstep.conf."
      $configText = Get-Content -Raw -Path $script:packageResult.GnustepConfigPath
      Assert-GpMatch -Actual $configText -Pattern '(?m)^GNUSTEP_SYSTEM_LIBRARY=\.\./\.\./System/Library$' -Message "GNUSTEP_SYSTEM_LIBRARY should be relative to the config file."
      Assert-GpMatch -Actual $configText -Pattern '(?m)^GNUSTEP_SYSTEM_TOOLS=\.\./\.\./System/Tools$' -Message "GNUSTEP_SYSTEM_TOOLS should point at the bundled tools (gdnc, gpbs)."
      Assert-GpMatch -Actual $configText -Pattern '(?m)^GNUSTEP_LOCAL_LIBRARY=\.\./\.\./System/Library$' -Message "The LOCAL domain should not fall back to the host's /usr/GNUstep/Local."
      Assert-GpTrue -Condition ($configText -notmatch '/usr/GNUstep') -Message "GNUstep.conf should name no host path."
      foreach ($path in @($script:packageResult.GnustepConfigPath, $script:packageResult.GnustepThemedConfigPath)) {
        Assert-GpMatch -Actual (Get-Content -Raw -Path $path) -Pattern '(?m)^GNUSTEP_USER_DIR_LIBRARY=GNUstep/Library/AppImage/com\.example\.SampleGNUstepLinuxApp$' -Message "$path should give the AppImage its own user Library, so host-built themes in ~/GNUstep/Library aren't loaded."
      }
      Assert-GpMatch -Actual $configText -Pattern '(?m)^GNUSTEP_USER_DEFAULTS_DIR=GNUstep/Defaults$' -Message "The user's defaults should stay where they are."
      $themedDir = Split-Path -Parent $script:packageResult.GnustepThemedConfigPath
      $themedDefaults = Get-Content -Raw -Path (Join-Path $themedDir "GlobalDefaults.plist")
      Assert-GpMatch -Actual $themedDefaults -Pattern '"GSTheme" = "Adwaita";' -Message "The themed config should default GSTheme through GlobalDefaults.plist."
      Assert-GpMatch -Actual $themedDefaults -Pattern '"GSX11HandlesWindowDecorations" = NO;' -Message "The themed config should carry the theme's own defaults."
      Assert-GpMatch -Actual $themedDefaults -Pattern '"GSFirstCommandKey" = "Control_R";' -Message "A theme default should override a global default with the same key."
      Assert-GpTrue -Condition ($themedDefaults -notmatch 'Control_L') -Message "The overridden global value should not also appear in the themed config."
      $plainDefaults = Get-Content -Raw -Path (Join-Path (Split-Path -Parent $script:packageResult.GnustepConfigPath) "GlobalDefaults.plist")
      foreach ($defaultsText in @($plainDefaults, $themedDefaults)) {
        Assert-GpMatch -Actual $defaultsText -Pattern ([regex]::Escape('"GSKeyBindingsFiles" = ("DefaultKeyBindings", "CommandWordMoves");')) -Message "keyBindings should load the stock bindings first, then the preset, in both configs."
      }
      $keyBindingsDir = [System.IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $script:packageResult.GnustepConfigPath) "../../System/Library/KeyBindings"))
      Assert-GpTrue -Condition (Test-Path -LiteralPath (Join-Path $keyBindingsDir "CommandWordMoves.dict")) -Message "The preset should be bundled under <systemRoot>/Library/KeyBindings."
      Assert-GpMatch -Actual (Get-Content -Raw -LiteralPath (Join-Path $keyBindingsDir "CommandWordMoves.dict")) -Pattern ([regex]::Escape('"Command-LeftArrow" = "moveWordLeft:";')) -Message "The bundled file should be the preset."
      Assert-GpMatch -Actual $plainDefaults -Pattern '"GSFirstCommandKey" = "Control_L";' -Message "The plain config should carry the manifest's global defaults."
      Assert-GpTrue -Condition ($plainDefaults -notmatch 'GSTheme') -Message "The plain config should set no theme."
      Assert-GpTrue -Condition ($plainDefaults -notmatch 'GSX11HandlesWindowDecorations') -Message "The theme's own defaults should not apply without the theme."
      $mode = (& stat -c '%a' $script:packageResult.GnustepConfigPath).Trim()
      Assert-GpEqual -Actual $mode -Expected "644" -Message "gnustep-base ignores a GNUstep.conf that others can write."

      $appRunText = Get-Content -Raw -Path $script:packageResult.AppRunPath
      Assert-GpMatch -Actual $appRunText -Pattern ([regex]::Escape('GP_GNUSTEP_CONFIG_FILE="${USR}/runtime/etc/GNUstep/GNUstep.conf"')) -Message "AppRun should default to the plain bundled config."
      Assert-GpMatch -Actual $appRunText -Pattern ([regex]::Escape('*:GNOME:*) GP_GNUSTEP_CONFIG_FILE="${USR}/runtime/etc/GNUstep-default-theme/GNUstep.conf" ;;')) -Message "AppRun should pick the themed config on the named desktops."
      Assert-GpMatch -Actual $appRunText -Pattern ([regex]::Escape('export GNUSTEP_CONFIG_FILE="$GP_GNUSTEP_CONFIG_FILE"')) -Message "AppRun should export GNUSTEP_CONFIG_FILE."
    }

    It "gives {@userRuntimeDir} a private directory of the app's own, the same for every launch" {
      $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-appimage-user-runtime-dir-" + [guid]::NewGuid().ToString("N"))
      try {
        $appDir = Join-Path $tempRoot "AppDir"
        New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
        & cp -a $script:packageResult.AppDirRoot $appDir
        # A stub entry reports the directory it was given and its mode.
        $entryPath = Join-Path $appDir "usr/app/SampleGNUstepLinuxApp.app/SampleGNUstepLinuxApp"
        Set-Content -Path $entryPath -Value @(
          '#!/bin/sh'
          'printf ''dir=%s\n'' "$GP_FIXTURE_RUNTIME_DIR"'
          'printf ''mode=%s\n'' "$(stat -c %a "$GP_FIXTURE_RUNTIME_DIR")"'
        )
        Set-GpUnixExecutable -Path $entryPath
        $appRun = Join-Path $appDir "AppRun"

        $appRunText = Get-Content -Raw -Path $appRun
        Assert-GpMatch -Actual $appRunText -Pattern ([regex]::Escape('export GP_FIXTURE_RUNTIME_DIR="${GP_USER_RUNTIME_DIR}"')) -Message "AppRun should expand {@userRuntimeDir} to the directory it makes."

        function Invoke-GpTestAppRun {
          param([hashtable]$Environment)
          $envArgs = @("HOME=$tempRoot") + @($Environment.Keys | ForEach-Object { "$_=$($Environment[$_])" })
          $output = @(& env -u XDG_RUNTIME_DIR @envArgs $appRun 2>&1 | ForEach-Object { [string]$_ })
          Assert-GpEqual -Actual $LASTEXITCODE -Expected 0 -Message ("AppRun should succeed. Output: " + [string]::Join("`n", $output))
          return [pscustomobject]@{
            Dir = (($output | Where-Object { $_ -like "dir=*" }) -replace '^dir=', '')
            Mode = (($output | Where-Object { $_ -like "mode=*" }) -replace '^mode=', '')
          }
        }

        $uid = (& id -u).Trim()
        $runtimeDir = Join-Path $tempRoot "run"
        New-Item -ItemType Directory -Force -Path $runtimeDir | Out-Null
        & chmod 0700 $runtimeDir
        $expected = Join-Path $runtimeDir "gp-com-example-samplegnusteplinuxapp-$uid"

        $first = Invoke-GpTestAppRun -Environment @{ XDG_RUNTIME_DIR = $runtimeDir }
        Assert-GpEqual -Actual $first.Dir -Expected $expected -Message "The directory should be the app's, under XDG_RUNTIME_DIR."
        Assert-GpEqual -Actual $first.Mode -Expected "700" -Message "Only the user should reach the directory."
        $second = Invoke-GpTestAppRun -Environment @{ XDG_RUNTIME_DIR = $runtimeDir }
        Assert-GpEqual -Actual $second.Dir -Expected $expected -Message "Every launch should get the same directory, so they share it."

        # Started from another packaged app, it gets its own directory, not the parent's.
        $otherApp = Join-Path $tempRoot "gp-org-example-other-$uid"
        New-Item -ItemType Directory -Force -Path $otherApp | Out-Null
        $child = Invoke-GpTestAppRun -Environment @{ XDG_RUNTIME_DIR = $runtimeDir; GP_USER_RUNTIME_DIR = $otherApp }
        Assert-GpEqual -Actual $child.Dir -Expected $expected -Message "An inherited directory of another app should not be used."

        # A directory that others can open is made private again.
        & chmod 0755 $expected
        $reopened = Invoke-GpTestAppRun -Environment @{ XDG_RUNTIME_DIR = $runtimeDir }
        Assert-GpEqual -Actual $reopened.Mode -Expected "700" -Message "An existing directory of the user's should be made private."

        # Without XDG_RUNTIME_DIR it goes in /tmp, where a symlink in its place is not followed.
        $tmpRoot = Join-Path $tempRoot "tmp"
        $decoy = Join-Path $tempRoot "decoy"
        New-Item -ItemType Directory -Force -Path $tmpRoot, $decoy | Out-Null
        $planted = "/tmp/gp-com-example-samplegnusteplinuxapp-$uid"
        if (-not (Test-Path $planted)) {
          & ln -s $decoy $planted
          try {
            $fallback = Invoke-GpTestAppRun -Environment @{ TMPDIR = $tmpRoot }
            Assert-GpTrue -Condition ($fallback.Dir -like "$tmpRoot/gp-com-example-samplegnusteplinuxapp-*") -Message "A symlink in /tmp should be passed over for a fresh directory. Got: $($fallback.Dir)"
            Assert-GpEqual -Actual $fallback.Mode -Expected "700" -Message "The fresh directory should be private."
            Assert-GpEqual -Actual @(Get-ChildItem -Force $decoy).Count -Expected 0 -Message "Nothing should be made through the symlink."

            # A process the app starts through AppRun again gets the same fresh directory.
            $relaunch = Invoke-GpTestAppRun -Environment @{ TMPDIR = $tmpRoot; GP_USER_RUNTIME_DIR = $fallback.Dir }
            Assert-GpEqual -Actual $relaunch.Dir -Expected $fallback.Dir -Message "A relaunch should keep the directory it was given, so the app's processes share it."

            # When no directory can be made at all, the launch goes on without the value.
            $failed = Invoke-GpTestAppRun -Environment @{ TMPDIR = (Join-Path $tempRoot "missing") }
            Assert-GpEqual -Actual $failed.Dir -Expected "" -Message "Without a directory, a value using {@userRuntimeDir} should stay unset."
          } finally {
            Remove-Item -Force $planted
          }
        }
      } finally {
        if (Test-Path $tempRoot) {
          Remove-Item -Recurse -Force $tempRoot
        }
      }
    }

    It "names the gnustep-gui tools missing from the bundled System/Tools" {
      $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-appimage-gui-tools-" + [guid]::NewGuid().ToString("N"))
      try {
        $systemRoot = Join-Path $tempRoot "usr/runtime/System"
        New-Item -ItemType Directory -Force -Path (Join-Path $systemRoot "Tools"), (Join-Path $tempRoot "usr/runtime/lib") | Out-Null
        Set-Content -Path (Join-Path $systemRoot "Tools/gdnc") -Value ""

        $missing = @(Get-GpAppImageMissingGuiTools -AppDirRoot $tempRoot -SystemRoot $systemRoot)
        Assert-GpEqual -Actual $missing.Count -Expected 0 -Message "Without gnustep-gui in the AppDir, no tools are required."

        Set-Content -Path (Join-Path $tempRoot "usr/runtime/lib/libgnustep-gui.so.0.32") -Value ""
        $missing = @(Get-GpAppImageMissingGuiTools -AppDirRoot $tempRoot -SystemRoot $systemRoot)
        Assert-GpEqual -Actual $missing -Expected @("gpbs", "make_services") -Message "A gnustep-gui AppDir should name each missing on-demand tool."

        Set-Content -Path (Join-Path $systemRoot "Tools/gpbs") -Value ""
        Set-Content -Path (Join-Path $systemRoot "Tools/make_services") -Value ""
        $missing = @(Get-GpAppImageMissingGuiTools -AppDirRoot $tempRoot -SystemRoot $systemRoot)
        Assert-GpEqual -Actual $missing.Count -Expected 0 -Message "With every tool bundled, nothing is missing."
      } finally {
        if (Test-Path $tempRoot) {
          Remove-Item -Recurse -Force $tempRoot
        }
      }
    }

    It "launches against the bundled GNUstep tree from any location, with the theme only on the named desktops" {
      $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-appimage-gnustep-config-" + [guid]::NewGuid().ToString("N"))
      try {
        # A copy elsewhere stands in for a different AppImage mount point.
        $relocated = Join-Path $tempRoot "mnt/AppDir"
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $relocated) | Out-Null
        & cp -a $script:packageResult.AppDirRoot $relocated
        $appRun = Join-Path $relocated "AppRun"
        $expectedLibrary = Join-Path $relocated "usr/runtime/System/Library"

        foreach ($case in @(
          @{ Desktop = "ubuntu:GNOME"; Config = "usr/runtime/etc/GNUstep-default-theme/GNUstep.conf"; Theme = "Adwaita" },
          @{ Desktop = "KDE"; Config = "usr/runtime/etc/GNUstep/GNUstep.conf"; Theme = "" }
        )) {
          $marker = Join-Path $tempRoot ("marker-" + [guid]::NewGuid().ToString("N") + ".txt")
          $run = Invoke-GpAppImageCapturedTool -FilePath $appRun -ArgumentList @() -Environment @{
            HOME = $tempRoot
            XDG_CURRENT_DESKTOP = $case.Desktop
            GNUSTEP_CONFIG_FILE = "/etc/GNUstep/GNUstep.conf"
            GP_APPIMAGE_SMOKE_MARKER_PATH = $marker
            GP_FIXTURE_EXPECT_GNUSTEP_CONFIG = "1"
          }
          Assert-GpEqual -Actual $run.ExitCode -Expected 0 -Message "AppRun should reach the bundled System/Library on $($case.Desktop). Output: $($run.Text)"
          $markerText = Get-Content -Raw -Path $marker
          Assert-GpMatch -Actual $markerText -Pattern ("(?m)^gnustep_config=" + [regex]::Escape((Join-Path $relocated $case.Config)) + "$") -Message "AppRun should override a host GNUSTEP_CONFIG_FILE with the bundled one on $($case.Desktop)."
          Assert-GpMatch -Actual $markerText -Pattern ("(?m)^gnustep_system_library=" + [regex]::Escape($expectedLibrary) + "$") -Message "GNUstep.conf should resolve into the relocated AppDir."
          Assert-GpMatch -Actual $markerText -Pattern ("(?m)^gnustep_theme=" + [regex]::Escape($case.Theme) + "$") -Message "The default theme should apply only on the named desktops."
        }
      } finally {
        if (Test-Path $tempRoot) {
          Remove-Item -Recurse -Force $tempRoot
        }
      }
    }

    It "stays in the caller's directory when launch.workingDirectory is {@callerDirectory}" {
      $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-appimage-caller-dir-" + [guid]::NewGuid().ToString("N"))
      $manifestPath = New-GpSiblingManifest -Customize {
        param($manifest)
        $manifest["launch"]["workingDirectory"] = "{@callerDirectory}"
      }
      try {
        Assert-GpEqual -Actual @(Test-GpManifestSchema -Path $manifestPath).Count -Expected 0 -Message "The schema should accept {@callerDirectory}."
        $context = Get-GpManifestContext -Path $manifestPath
        Assert-GpEqual -Actual @(Test-GpManifest -Manifest $context.Manifest).Count -Expected 0 -Message "The validator should accept {@callerDirectory}."
        $config = Get-GpAppImageConfig -Context $context
        Assert-GpEqual -Actual (Get-GpLaunchContract -Context $context).WorkingDirectoryPath -Expected $null -Message "{@callerDirectory} has no path in the package."

        $appDir = Join-Path $tempRoot "AppDir"
        New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
        & cp -a $script:packageResult.AppDirRoot $appDir
        $appRun = Write-GpAppImageAppRun -Context $context -Config $config -AppDirRoot $appDir -LogPath (Join-Path $tempRoot "apprun.log")
        $entryPath = Join-Path $appDir "usr/app/SampleGNUstepLinuxApp.app/SampleGNUstepLinuxApp"
        Set-Content -Path $entryPath -Value @(
          '#!/bin/sh'
          'printf ''cwd=%s\n'' "$(pwd)"'
          'for a do printf ''arg=[%s]\n'' "$a"; done'
        )
        Set-GpUnixExecutable -Path $entryPath

        $callerDir = Join-Path $tempRoot "home"
        New-Item -ItemType Directory -Force -Path (Join-Path $callerDir "Pictures") | Out-Null
        Set-Content -Path (Join-Path $callerDir "Pictures/x.png") -Value ""
        $output = @(& env "HOME=$tempRoot" sh -c 'cd "$1" && shift && exec "$@"' sh $callerDir $appRun "Pictures/x.png" 2>&1)
        Assert-GpEqual -Actual $LASTEXITCODE -Expected 0 -Message ("AppRun should succeed. Output: " + [string]::Join("`n", $output))
        $lines = @($output | ForEach-Object { [string]$_ } | Where-Object { $_ -match '^(cwd=|arg=\[)' })
        Assert-GpEqual -Actual $lines -Expected @(
          "cwd=$callerDir"
          "arg=[$callerDir/Pictures/x.png]"
        ) -Message "The app should start in the caller's directory, with relative arguments still made absolute."

        $windowsContext = $context.PSObject.Copy()
        $windowsContext.TargetPlatform = "windows"
        $threw = $false
        try { Get-GpLaunchContract -Context $windowsContext | Out-Null } catch { $threw = $_.Exception.Message -match 'platformOverrides\.linux' }
        Assert-GpTrue -Condition $threw -Message "{@callerDirectory} should be refused outside Linux, pointing at platformOverrides.linux."
      } finally {
        Remove-Item -Force -ErrorAction SilentlyContinue $manifestPath
        if (Test-Path $tempRoot) {
          Remove-Item -Recurse -Force $tempRoot
        }
      }
    }

    It "tells the updater how many launch arguments AppRun added" {
      $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-appimage-arguments-" + [guid]::NewGuid().ToString("N"))
      try {
        New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
        foreach ($case in @(
          @{ Name = "two"; Arguments = @("--packaged", "two words"); Expected = @("count=2", "arg=[--packaged]", "arg=[two words]", "arg=[--user]") }
          @{ Name = "none"; Arguments = @(); Expected = @("count=unset", "arg=[--user]") }
        )) {
          $script:launchArguments = $case.Arguments
          $manifestPath = New-GpSiblingManifest -Customize {
            param($manifest)
            $manifest["launch"]["arguments"] = @($script:launchArguments)
          }
          try {
            $context = Get-GpManifestContext -Path $manifestPath
            $config = Get-GpAppImageConfig -Context $context
            $appDir = Join-Path $tempRoot $case.Name
            & cp -a $script:packageResult.AppDirRoot $appDir
            $appRun = Write-GpAppImageAppRun -Context $context -Config $config -AppDirRoot $appDir -LogPath (Join-Path $tempRoot "apprun.log")
            $entryPath = Join-Path $appDir "usr/app/SampleGNUstepLinuxApp.app/SampleGNUstepLinuxApp"
            Set-Content -Path $entryPath -Value @(
              '#!/bin/sh'
              'printf ''count=%s\n'' "${GP_LAUNCHER_ARGUMENT_COUNT-unset}"'
              'for a do printf ''arg=[%s]\n'' "$a"; done'
            )
            Set-GpUnixExecutable -Path $entryPath
            # A count left over from a packaged app that started this one.
            $output = @(& env "HOME=$tempRoot" "GP_LAUNCHER_ARGUMENT_COUNT=7" $appRun "--user" 2>&1)
            Assert-GpEqual -Actual $LASTEXITCODE -Expected 0 -Message ("AppRun should succeed. Output: " + [string]::Join("`n", $output))
            $lines = @($output | ForEach-Object { [string]$_ } | Where-Object { $_ -match '^(count=|arg=\[)' })
            Assert-GpEqual -Actual $lines -Expected $case.Expected -Message "AppRun should count only the manifest's own arguments ($($case.Name))."
          } finally {
            Remove-Item -Force -ErrorAction SilentlyContinue $manifestPath
          }
        }
      } finally {
        if (Test-Path $tempRoot) {
          Remove-Item -Recurse -Force $tempRoot
        }
      }
    }

    It "starts xdg-open children with the host's environment and directory" {
      $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-appimage-host-env-" + [guid]::NewGuid().ToString("N"))
      try {
        # Like a real app: the bundled library directory goes first on LD_LIBRARY_PATH.
        $manifestPath = New-GpSiblingManifest -Customize {
          param($manifest)
          $manifest["launch"]["env"]["LD_LIBRARY_PATH"] = [ordered]@{ value = "{@runtimeRoot}/lib"; policy = "prepend" }
        }
        $context = Get-GpManifestContext -Path $manifestPath
        $config = Get-GpAppImageConfig -Context $context
        $appDir = Join-Path $tempRoot "AppDir"
        New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
        & cp -a $script:packageResult.AppDirRoot $appDir
        $appRun = Write-GpAppImageAppRun -Context $context -Config $config -AppDirRoot $appDir -LogPath (Join-Path $tempRoot "apprun.log")
        Assert-GpTrue -Condition (Test-Path (Join-Path $appDir "gp-bin/xdg-open")) -Message "The AppDir should ship gp-bin/xdg-open."

        # The app opens a URL the way NSWorkspace falls back to: xdg-open on PATH.
        $entryPath = Join-Path $appDir "usr/app/SampleGNUstepLinuxApp.app/SampleGNUstepLinuxApp"
        Set-Content -Path $entryPath -Value @(
          '#!/bin/sh'
          'printf ''app_ld=%s\n'' "${LD_LIBRARY_PATH:-}"'
          'exec xdg-open "https://example.invalid/page"'
        )
        Set-GpUnixExecutable -Path $entryPath

        # The host's xdg-open reports what it was started with.
        $hostBin = Join-Path $tempRoot "hostbin"
        New-Item -ItemType Directory -Force -Path $hostBin | Out-Null
        $hostTool = Join-Path $hostBin "xdg-open"
        Set-Content -Path $hostTool -Value @(
          '#!/bin/sh'
          'printf ''host_cwd=%s\n'' "$(pwd)"'
          'printf ''host_ld=%s\n'' "${LD_LIBRARY_PATH-<unset>}"'
          'printf ''host_path=%s\n'' "$PATH"'
          'printf ''host_gnustep_conf=%s\n'' "${GNUSTEP_CONFIG_FILE-<unset>}"'
          'printf ''host_appdir=%s\n'' "${APPDIR-<unset>}"'
          'printf ''host_gp_vars=%s\n'' "$(env | grep -c ''^GP_HOST_'')"'
          'printf ''host_arg=%s\n'' "$1"'
        )
        Set-GpUnixExecutable -Path $hostTool

        $callerDir = Join-Path $tempRoot "home"
        New-Item -ItemType Directory -Force -Path $callerDir | Out-Null
        $hostPath = "${hostBin}:/usr/bin:/bin"

        foreach ($case in @(
          @{ Name = "host LD_LIBRARY_PATH set"; Env = @("LD_LIBRARY_PATH=/host/lib"); ExpectedLd = "/host/lib" },
          @{ Name = "host LD_LIBRARY_PATH unset"; Env = @(); ExpectedLd = "<unset>" }
        )) {
          $envArgs = @("-i", "HOME=$tempRoot", "PATH=$hostPath") + $case.Env
          $output = @(& env @envArgs sh -c 'cd "$1" && shift && exec "$@"' sh $callerDir $appRun 2>&1 | ForEach-Object { [string]$_ })
          Assert-GpEqual -Actual $LASTEXITCODE -Expected 0 -Message ("AppRun should succeed ($($case.Name)). Output: " + [string]::Join("`n", $output))
          $appLd = @($output | Where-Object { $_ -like 'app_ld=*' })[0]
          Assert-GpTrue -Condition ($appLd -like "*$appDir*") -Message "The app itself should still get the bundled LD_LIBRARY_PATH ($($case.Name)). Got: $appLd"
          $hostLines = @($output | Where-Object { $_ -like 'host_*' })
          Assert-GpEqual -Actual $hostLines -Expected @(
            "host_cwd=$callerDir"
            "host_ld=$($case.ExpectedLd)"
            "host_path=$hostPath"
            "host_gnustep_conf=<unset>"
            "host_appdir=<unset>"
            "host_gp_vars=0"
            "host_arg=https://example.invalid/page"
          ) -Message "xdg-open's child should get the host's environment and the caller's directory ($($case.Name))."
        }
      } finally {
        Remove-Item -Force -ErrorAction SilentlyContinue $manifestPath
        if (Test-Path $tempRoot) {
          Remove-Item -Recurse -Force $tempRoot
        }
      }
    }

    It "runs a host program through gp-host-run, in the app's current directory" {
      $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-appimage-host-run-" + [guid]::NewGuid().ToString("N"))
      try {
        $binRoot = Join-Path $tempRoot "AppDir/gp-bin"
        $hostBin = Join-Path $tempRoot "host bin"
        $workDir = Join-Path $tempRoot "work dir"
        New-Item -ItemType Directory -Force -Path $hostBin, $workDir | Out-Null
        Write-GpAppImageHostToolWrappers -AppDirRoot (Join-Path $tempRoot "AppDir") -LogPath (Join-Path $tempRoot "wrappers.log")

        # A dummy host program, and a bundled one of the same name that must not run.
        $hostTool = Join-Path $hostBin "gp-dummy-tool"
        Set-Content -Path $hostTool -Value @(
          '#!/bin/sh'
          'printf ''cwd=%s\n'' "$(pwd)"'
          'printf ''ld=%s\n'' "${LD_LIBRARY_PATH-<unset>}"'
          'printf ''conf=%s\n'' "${GNUSTEP_CONFIG_FILE-<unset>}"'
          'printf ''path=%s\n'' "$PATH"'
          'printf ''markers=%s\n'' "$(env | grep -c -e ''^GP_HOST_'' -e ''^APPDIR='')"'
          'for arg do printf ''arg=<%s>\n'' "$arg"; done'
          'exit 7'
        )
        $shadow = Join-Path $binRoot "gp-dummy-tool"
        Set-Content -Path $shadow -Value @('#!/bin/sh', 'echo bundled')
        Set-GpUnixExecutable -Path $hostTool
        Set-GpUnixExecutable -Path $shadow

        $hostPath = "${binRoot}:${hostBin}:/usr/bin:/bin"
        $envArgs = @(
          "-i", "PATH=/bundled:/usr/bin:/bin", "LD_LIBRARY_PATH=/bundled/lib", "GNUSTEP_CONFIG_FILE=/bundled/conf", "APPDIR=/bundled",
          "GP_HOST_VARS=PATH LD_LIBRARY_PATH GNUSTEP_CONFIG_FILE", "GP_HOST_PATH=$hostPath", "GP_HOST_LD_LIBRARY_PATH=",
          "GP_HOST_UNSET= GNUSTEP_CONFIG_FILE", "GP_HOST_PWD=/"
        )
        $runner = Join-Path $binRoot "gp-host-run"
        $output = @(& env @envArgs sh -c 'cd "$1" && shift && exec "$@"' sh $workDir $runner gp-dummy-tool 'a b' '*' '$HOME' '' '--' 2>&1 | ForEach-Object { [string]$_ })
        Assert-GpEqual -Actual $LASTEXITCODE -Expected 7 -Message ("The program's exit code should come back. Output: " + [string]::Join("`n", $output))
        Assert-GpEqual -Actual $output -Expected @(
          "cwd=$workDir", "ld=", "conf=<unset>", "path=$hostPath", "markers=0",
          "arg=<a b>", "arg=<*>", 'arg=<$HOME>', "arg=<>", "arg=<-->"
        ) -Message "The host program should get the host's environment, the current directory and literal arguments."

        & env @envArgs $runner gp-no-such-tool 2>&1 | Out-Null
        Assert-GpEqual -Actual $LASTEXITCODE -Expected 127 -Message "A missing program should exit 127."
        & env @envArgs $runner 2>&1 | Out-Null
        Assert-GpEqual -Actual $LASTEXITCODE -Expected 2 -Message "No program should exit 2."
      } finally {
        if (Test-Path $tempRoot) {
          Remove-Item -Recurse -Force $tempRoot
        }
      }
    }

    It "embeds no GitHub update information for a self-hosted app" {
      $context = Get-GpManifestContext -Path (Join-Path $script:repoRoot "examples/sample-linux/package.manifest.json")
      $context.Manifest["updates"] = @{
        enabled = $true; provider = "static-https-feed"; channel = "stable"
        feedUrl = "https://updates.example.invalid/stable.json"
        static = @{ assetBaseUrl = "https://updates.example.invalid/{version}/" }
      }
      $context.Manifest["backends"]["appimage"]["updates"] = @{ embedUpdateInformation = $true }
      $config = Get-GpAppImageConfig -Context $context
      Assert-GpTrue -Condition ([string]::IsNullOrEmpty($config.Updates.UpdateInformation)) -Message "A self-hosted app has no GitHub release to name."
      Assert-GpTrue -Condition (-not $config.Updates.EmbedUpdateInformation) -Message "The metadata should say nothing was embedded."

      $explicit = "zsync|https://updates.example.invalid/latest.zsync"
      $context.Manifest["backends"]["appimage"]["updates"]["updateInformation"] = $explicit
      Assert-GpEqual -Actual (Get-GpAppImageConfig -Context $context).Updates.UpdateInformation -Expected $explicit -Message "Explicit update information should still be embedded."
    }

    It "passes the caller's environment to the app as GP_HOST_*" {
      # docs/launch-contract.md describes this as a stable interface: set
      # (even empty) becomes GP_HOST_<name>, unset goes into GP_HOST_UNSET, a
      # prepend key that was unset also gets an empty GP_HOST_<name>, and a
      # relaunch from inside the AppImage keeps the first launch's values.
      $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-appimage-host-contract-" + [guid]::NewGuid().ToString("N"))
      try {
        $appDir = Join-Path $tempRoot "AppDir"
        New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
        & cp -a $script:packageResult.AppDirRoot $appDir
        $appRun = Join-Path $appDir "AppRun"
        $entryPath = Join-Path $appDir "usr/app/SampleGNUstepLinuxApp.app/SampleGNUstepLinuxApp"
        Set-Content -Path $entryPath -Value @(
          '#!/bin/sh'
          'if [ "${GP_TEST_RELAUNCH:-}" = 1 ]; then GP_TEST_RELAUNCH=2 GNUSTEP_CONFIG_FILE=/inner/GNUstep.conf exec "$GP_TEST_APPRUN"; fi'
          'printf ''conf=%s\n'' "${GNUSTEP_CONFIG_FILE-<unset>}"'
          'printf ''host_conf=%s\n'' "${GP_HOST_GNUSTEP_CONFIG_FILE-<unset>}"'
          'printf ''host_xdg=%s\n'' "${GP_HOST_XDG_DATA_DIRS-<unset>}"'
          'printf ''unset=%s\n'' "$(echo ${GP_HOST_UNSET-<unset>})"'
          'printf ''vars=%s\n'' "${GP_HOST_VARS-<unset>}"'
          'printf ''pwd=%s\n'' "${GP_HOST_PWD-<unset>}"'
        )
        Set-GpUnixExecutable -Path $entryPath

        $callerDir = Join-Path $tempRoot "home"
        New-Item -ItemType Directory -Force -Path $callerDir | Out-Null

        function Invoke-GpContractAppRun {
          param([string[]]$Environment)
          $envArgs = @("-i", "HOME=$tempRoot", "PATH=/usr/bin:/bin", "GP_TEST_APPRUN=$appRun") + $Environment
          $output = @(& env @envArgs sh -c 'cd "$1" && shift && exec "$@"' sh $callerDir $appRun 2>&1 | ForEach-Object { [string]$_ })
          Assert-GpEqual -Actual $LASTEXITCODE -Expected 0 -Message ("AppRun should succeed. Output: " + [string]::Join("`n", $output))
          $values = @{}
          foreach ($line in $output) {
            if ($line -match '^(conf|host_conf|host_xdg|unset|vars|pwd)=(.*)$') { $values[$Matches[1]] = $Matches[2] }
          }
          return $values
        }

        $set = Invoke-GpContractAppRun -Environment @("GNUSTEP_CONFIG_FILE=/host/GNUstep.conf", "XDG_DATA_DIRS=/host/share")
        Assert-GpTrue -Condition ($set.conf -like "$appDir/*") -Message "The app should run with the bundled GNUstep.conf. Got: $($set.conf)"
        Assert-GpEqual -Actual $set.host_conf -Expected "/host/GNUstep.conf" -Message "GP_HOST_GNUSTEP_CONFIG_FILE should hold the caller's value."
        Assert-GpEqual -Actual $set.host_xdg -Expected "/host/share" -Message "A prepend key should keep the caller's value in GP_HOST_<key>."
        Assert-GpTrue -Condition (-not (" $($set.unset) " -match ' (GNUSTEP_CONFIG_FILE|XDG_DATA_DIRS) ')) -Message "Set variables shouldn't be in GP_HOST_UNSET. Got: $($set.unset)"
        foreach ($name in @("PATH", "LD_LIBRARY_PATH", "GNUSTEP_CONFIG_FILE", "FONTCONFIG_FILE", "FONTCONFIG_PATH", "XDG_DATA_DIRS", "GSTheme")) {
          Assert-GpTrue -Condition ((" " + $set.vars + " ") -like "* $name *") -Message "GP_HOST_VARS should list $name. Got: $($set.vars)"
        }
        Assert-GpEqual -Actual $set.pwd -Expected $callerDir -Message "GP_HOST_PWD should be the caller's directory."

        $empty = Invoke-GpContractAppRun -Environment @("GNUSTEP_CONFIG_FILE=")
        Assert-GpEqual -Actual $empty.host_conf -Expected "" -Message "An empty caller value should be saved as an empty GP_HOST_<name>, not as unset."
        Assert-GpTrue -Condition (-not (" $($empty.unset) " -like "* GNUSTEP_CONFIG_FILE *")) -Message "An empty caller value shouldn't be in GP_HOST_UNSET. Got: $($empty.unset)"

        $unset = Invoke-GpContractAppRun -Environment @()
        Assert-GpEqual -Actual $unset.host_conf -Expected "<unset>" -Message "An unset caller value should leave GP_HOST_<name> unset."
        Assert-GpTrue -Condition ((" $($unset.unset) " -like "* GNUSTEP_CONFIG_FILE *") -and (" $($unset.unset) " -like "* XDG_DATA_DIRS *")) -Message "Unset caller values should be in GP_HOST_UNSET. Got: $($unset.unset)"
        Assert-GpEqual -Actual $unset.host_xdg -Expected "" -Message "An unset prepend key also gets an empty GP_HOST_<key>, which is why GP_HOST_UNSET is read first."

        $relaunch = Invoke-GpContractAppRun -Environment @("GNUSTEP_CONFIG_FILE=/host/GNUstep.conf", "GP_TEST_RELAUNCH=1")
        Assert-GpEqual -Actual $relaunch.host_conf -Expected "/host/GNUstep.conf" -Message "A relaunch from inside the AppImage should keep the first launch's GP_HOST_* values."
        Assert-GpTrue -Condition ($relaunch.conf -like "$appDir/*") -Message "The relaunched app should still run with the bundled GNUstep.conf. Got: $($relaunch.conf)"
      } finally {
        if (Test-Path $tempRoot) {
          Remove-Item -Recurse -Force $tempRoot
        }
      }
    }

    It "resolves relative path arguments against the caller's directory, not the working directory" {
      $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-appimage-relative-args-" + [guid]::NewGuid().ToString("N"))
      try {
        $appDir = Join-Path $tempRoot "AppDir"
        New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
        & cp -a $script:packageResult.AppDirRoot $appDir
        # A stub entry reports where it runs and what it receives.
        $entryPath = Join-Path $appDir "usr/app/SampleGNUstepLinuxApp.app/SampleGNUstepLinuxApp"
        Set-Content -Path $entryPath -Value @(
          '#!/bin/sh'
          'printf ''cwd=%s\n'' "$(pwd)"'
          'for a do printf ''arg=[%s]\n'' "$a"; done'
        )
        Set-GpUnixExecutable -Path $entryPath
        $appRun = Join-Path $appDir "AppRun"
        $workingDirectory = Join-Path $appDir "usr/app/SampleGNUstepLinuxApp.app"

        $callerDir = Join-Path $tempRoot "home"
        New-Item -ItemType Directory -Force -Path (Join-Path $callerDir "Pictures"), (Join-Path $callerDir "My Docs"), (Join-Path $callerDir "logs") | Out-Null
        # YES is there so the -NSDebugLog YES case shows that an option's value stays as is.
        foreach ($file in @("Pictures/x.png", "notes.txt", "My Docs/a b.md", "YES")) {
          Set-Content -Path (Join-Path $callerDir $file) -Value ""
        }

        function Invoke-GpTestAppRun {
          param([string]$From, [string[]]$Arguments)
          $output = @(& env "HOME=$tempRoot" sh -c 'cd "$1" && shift && exec "$@"' sh $From $appRun @Arguments 2>&1)
          Assert-GpEqual -Actual $LASTEXITCODE -Expected 0 -Message ("AppRun should succeed. Output: " + [string]::Join("`n", $output))
          return @($output | ForEach-Object { [string]$_ } | Where-Object { $_ -match '^(cwd=|arg=\[)' })
        }

        # Launched from a terminal in the user's home.
        $terminal = Invoke-GpTestAppRun -From $callerDir -Arguments @(
          "Pictures/x.png", "notes.txt", "./notes.txt", "My Docs/a b.md", "exports/new.png",
          "missing.txt", "--foo=bar", "-NSDebugLog", "YES", "-Key", "notes.txt", "-GSLogFile", "logs/run.txt", "-Type", "text/plain", "-Dump", "exports/new.png", "--out", "notes.txt",
          "https://example.invalid/a?b=c", "mailto:someone@example.invalid", ""
        )
        Assert-GpEqual -Actual $terminal -Expected @(
          "cwd=$workingDirectory"
          "arg=[$callerDir/Pictures/x.png]"
          "arg=[$callerDir/notes.txt]"
          "arg=[$callerDir/notes.txt]"
          "arg=[$callerDir/My Docs/a b.md]"
          "arg=[$callerDir/exports/new.png]"
          "arg=[missing.txt]"
          "arg=[--foo=bar]"
          "arg=[-NSDebugLog]"
          "arg=[YES]"
          "arg=[-Key]"
          "arg=[notes.txt]"
          "arg=[-GSLogFile]"
          "arg=[$callerDir/logs/run.txt]"
          "arg=[-Type]"
          "arg=[text/plain]"
          "arg=[-Dump]"
          "arg=[exports/new.png]"
          "arg=[--out]"
          "arg=[$callerDir/notes.txt]"
          "arg=[https://example.invalid/a?b=c]"
          "arg=[mailto:someone@example.invalid]"
          "arg=[]"
        ) -Message "Relative paths should resolve against the caller's directory, while the app still runs in launch.workingDirectory; options, a -Key option's plain value or a slash value whose folder is missing (-Type text/plain), and URLs pass through."

        # A file manager or desktop launcher passes absolute paths or file URLs from wherever it runs.
        $absolute = Join-Path $callerDir "Pictures/x.png"
        $fileManager = Invoke-GpTestAppRun -From "/" -Arguments @($absolute, "file://$absolute")
        Assert-GpEqual -Actual $fileManager -Expected @(
          "cwd=$workingDirectory"
          "arg=[$absolute]"
          "arg=[file://$absolute]"
        ) -Message "Absolute paths and file URLs should reach the app unchanged."

        $noArguments = Invoke-GpTestAppRun -From $callerDir -Arguments @()
        Assert-GpEqual -Actual $noArguments -Expected @("cwd=$workingDirectory") -Message "A launch without arguments should pass none."
      } finally {
        if (Test-Path $tempRoot) {
          Remove-Item -Recurse -Force $tempRoot
        }
      }
    }

    It "satisfies the semantic AppImage package contract in the AppDir" {
      $contract = Invoke-GpPackageContractAssertions -Context $script:packageContext -Scope "package" -Backend "appimage" -RootPath $script:packageResult.AppDirRoot

      Assert-GpEqual -Actual $contract.HasIssues -Expected $false -Message "The AppDir should satisfy the declared package contract."
      Assert-GpMatch -Actual ([string]::Join("`n", @($contract.Lines))) -Pattern "defaultTheme" -Message "The AppImage package contract should include declarative packaged defaults."
      Assert-GpMatch -Actual ([string]::Join("`n", @($contract.Lines))) -Pattern "bundled-theme" -Message "The AppImage package contract should include semantic bundled theme assertions."
      Assert-GpMatch -Actual ([string]::Join("`n", @($contract.Lines))) -Pattern "Adwaita\.theme" -Message "Bundled-theme diagnostics should include the concrete theme path candidate."
    }

    It "renders desktop metadata and generated MIME types" {
      $desktopText = Get-Content -Raw -Path $script:packageResult.DesktopEntryPath
      $mimeText = Get-Content -Raw -Path $script:packageResult.MimePackagePath

      Assert-GpMatch -Actual $desktopText -Pattern "Name=Sample GNUstep Linux App" -Message "Desktop entry should use the package display name."
      Assert-GpMatch -Actual $desktopText -Pattern "Exec=AppRun %F" -Message "Desktop entry should route launches through AppRun."
      Assert-GpMatch -Actual $desktopText -Pattern "MimeType=application/x-samplegnusteplinuxapp-samplelinux;" -Message "Desktop entry should include the generated MIME type."
      Assert-GpMatch -Actual $desktopText -Pattern "(?m)^StartupWMClass=SampleGNUstepLinuxApp\r?$" -Message "By default StartupWMClass should be the launch entry's file name, the GNUstep app's window class."
      Assert-GpMatch -Actual $mimeText -Pattern "glob pattern='\*\.samplelinux'" -Message "Generated MIME package should describe the staged extension association."
    }

    It "takes StartupWMClass from backends.appimage.startupWMClass when it is set" {
      $manifestPath = New-GpSiblingManifest {
        param($manifest)
        $manifest["backends"]["appimage"]["startupWMClass"] = "SampleWindowClass"
      }
      try {
        $config = Get-GpAppImageConfig -Context (Get-GpManifestContext -Path $manifestPath)
        Assert-GpEqual -Actual $config.StartupWMClass -Expected "SampleWindowClass" -Message "An explicit startupWMClass should win over the launch entry's name."
      } finally {
        Remove-Item -Force $manifestPath -ErrorAction SilentlyContinue
      }
    }

    It "keeps the host's user Library when gnustepConfig.userLibrary is host, and rejects other values" {
      $manifestPath = New-GpSiblingManifest {
        param($manifest)
        $manifest["backends"]["appimage"]["gnustepConfig"]["userLibrary"] = "host"
      }
      try {
        $context = Get-GpManifestContext -Path $manifestPath
        $logPath = Join-Path $script:packageConfig.OutputPaths.LogRoot "pester-appimage-package-host-user-library.log"
        $result = Invoke-GpAppImagePackage -Context $context -LogPath $logPath
        foreach ($path in @($result.GnustepConfigPath, $result.GnustepThemedConfigPath)) {
          Assert-GpTrue -Condition ((Get-Content -Raw -Path $path) -notmatch 'GNUSTEP_USER_DIR_LIBRARY') -Message "$path should leave the user Library alone with userLibrary = host."
        }
      } finally {
        Remove-Item -Force $manifestPath -ErrorAction SilentlyContinue
      }

      $badManifestPath = New-GpSiblingManifest {
        param($manifest)
        $manifest["backends"]["appimage"]["gnustepConfig"]["userLibrary"] = "shared"
      }
      try {
        $failed = $false
        try {
          $null = Get-GpAppImageConfig -Context (Get-GpManifestContext -Path $badManifestPath)
        } catch {
          $failed = $_.Exception.Message -match "userLibrary must be 'app' or 'host'"
        }
        Assert-GpTrue -Condition $failed -Message "An unknown userLibrary value should be rejected."
      } finally {
        Remove-Item -Force $badManifestPath -ErrorAction SilentlyContinue
      }
    }

    It "packages an app that declares no file associations" {
      $manifestPath = New-GpSiblingManifest {
        param($manifest)
        $manifest["integrations"]["fileAssociations"] = @()
      }

      try {
        $context = Get-GpManifestContext -Path $manifestPath
        $logPath = Join-Path $script:packageConfig.OutputPaths.LogRoot "pester-appimage-package-no-associations.log"
        $result = Invoke-GpAppImagePackage -Context $context -LogPath $logPath
        $desktopText = Get-Content -Raw -Path $result.DesktopEntryPath
        $metadata = Get-GpJsonFile -Path $result.MetadataPath

        Assert-GpTrue -Condition (Test-Path $result.ArtifactPath) -Message "An app without file associations should still produce an AppImage."
        Assert-GpTrue -Condition ([string]::IsNullOrWhiteSpace([string]$result.MimePackagePath)) -Message "No MIME package should be generated without file associations."
        Assert-GpMatch -Actual $desktopText -Pattern "(?m)^Exec=AppRun\r?$" -Message "Without associations the desktop entry should not take file arguments."
        Assert-GpTrue -Condition ($desktopText -notmatch "(?m)^MimeType=") -Message "Without associations the desktop entry should omit MimeType."
        Assert-GpEqual -Actual @($metadata["desktop"]["mimeTypes"] | Where-Object { $_ }).Count -Expected 0 -Message "AppImage metadata should record no MIME types."
      } finally {
        if (Test-Path $manifestPath) {
          Remove-Item -Force $manifestPath
        }
      }
    }

    It "bundles fonts with their license and adds them after the host's fontconfig setup" {
      $fontSourceRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-appimage-fonts-" + [guid]::NewGuid().ToString("N"))
      New-Item -ItemType Directory -Force -Path $fontSourceRoot | Out-Null
      # A real font when the host has one, so fontconfig can be asked about it; any file otherwise.
      $hostFont = @(Get-ChildItem -Path "/usr/share/fonts" -Recurse -Filter "*.ttf" -ErrorAction SilentlyContinue | Select-Object -First 1)
      $fontPath = Join-Path $fontSourceRoot "GpFixtureSans.ttf"
      if ($hostFont.Count -gt 0) {
        Copy-Item -LiteralPath $hostFont[0].FullName -Destination $fontPath
      } else {
        Set-Content -Path $fontPath -Value "not a font" -Encoding ascii
      }
      $licensePath = Join-Path $fontSourceRoot "LICENSE"
      Set-Content -Path $licensePath -Value "Fixture font license" -Encoding ascii

      $manifestPath = New-GpSiblingManifest {
        param($manifest)
        $manifest["backends"]["appimage"]["fonts"] = @{
          bundle = @(
            @{
              name = "Fixture Sans"
              files = @($fontPath)
              licenseFile = $licensePath
              license = "Bitstream-Vera"
              homepage = "https://example.invalid/fixture-sans"
            }
          )
        }
      }

      # The fixture stages a fonts.conf of its own, which bundling fonts refuses to replace.
      $stagedFontConfig = Join-Path $script:packageConfig.StageRoot "runtime/etc/fonts/fonts.conf"
      $stagedFontConfigAside = "$stagedFontConfig.pester-aside"
      Move-Item -LiteralPath $stagedFontConfig -Destination $stagedFontConfigAside
      try {
        $context = Get-GpManifestContext -Path $manifestPath
        $logPath = Join-Path $script:packageConfig.OutputPaths.LogRoot "pester-appimage-package-fonts.log"
        $result = Invoke-GpAppImagePackage -Context $context -LogPath $logPath
        $runtimeRoot = Join-Path $result.AppDirRoot "usr/runtime"
        $bundledFont = Join-Path $runtimeRoot "share/fonts/fixture-sans/GpFixtureSans.ttf"
        $fontConfigPath = Join-Path $runtimeRoot "etc/fonts/fonts.conf"

        Assert-GpTrue -Condition (Test-Path $bundledFont) -Message "The font should be copied under the runtime's share/fonts."
        Assert-GpEqual -Actual (Get-Content -Raw -Path (Join-Path $result.AppDirRoot "usr/metadata/licenses/fonts/fixture-sans.txt")).Trim() -Expected "Fixture font license" -Message "The font's license should ship with it."
        $noticeText = Get-Content -Raw -Path $result.NoticeReportPath
        Assert-GpMatch -Actual $noticeText -Pattern '(?m)^\[Fixture Sans \(font\)\]' -Message "The notice report should list the bundled font."
        Assert-GpMatch -Actual $noticeText -Pattern '(?m)^Bundled notice path: metadata/licenses/fonts/fixture-sans\.txt' -Message "The notice report should point at the font's license."

        $configText = Get-Content -Raw -Path $fontConfigPath
        $includeIndex = $configText.IndexOf('<include ignore_missing="yes">/etc/fonts/fonts.conf</include>')
        $dirIndex = $configText.IndexOf('<dir prefix="relative">../../share/fonts</dir>')
        Assert-GpTrue -Condition ($includeIndex -ge 0) -Message "fonts.conf should include the host's configuration. Actual: $configText"
        Assert-GpTrue -Condition ($dirIndex -gt $includeIndex) -Message "fonts.conf should add the bundled fonts after the host's configuration. Actual: $configText"
        $appRunText = Get-Content -Raw -Path $result.AppRunPath
        Assert-GpMatch -Actual $appRunText -Pattern ([regex]::Escape('export FONTCONFIG_FILE="$RUNTIME_ROOT/etc/fonts/fonts.conf"')) -Message "AppRun should point fontconfig at the generated file."
        Assert-GpMatch -Actual $appRunText -Pattern ([regex]::Escape('export FONTCONFIG_PATH="/etc/fonts"')) -Message "With generated fonts.conf, AppRun should resolve the host's relative conf.d include against /etc/fonts."

        if ($hostFont.Count -gt 0 -and (Get-Command fc-list -ErrorAction SilentlyContinue)) {
          $cacheHome = Join-Path $fontSourceRoot "cache"
          $listing = Invoke-GpAppImageCapturedTool -FilePath "fc-list" -ArgumentList @(":", "file") -Environment @{
            FONTCONFIG_FILE = $fontConfigPath
            FONTCONFIG_PATH = "/etc/fonts"
            XDG_CACHE_HOME = $cacheHome
          }
          Assert-GpMatch -Actual $listing.Text -Pattern ([regex]::Escape($bundledFont)) -Message "fontconfig should find the bundled font through the generated fonts.conf."
          Assert-GpMatch -Actual $listing.Text -Pattern ([regex]::Escape($hostFont[0].FullName)) -Message "fontconfig should still see the host's fonts."
        }
      } finally {
        Move-Item -LiteralPath $stagedFontConfigAside -Destination $stagedFontConfig -Force
        foreach ($path in @($manifestPath, $fontSourceRoot)) {
          if (Test-Path $path) {
            Remove-Item -Recurse -Force $path
          }
        }
      }
    }

    It "refuses to replace a fonts.conf the stage already has" {
      $manifestPath = New-GpSiblingManifest {
        param($manifest)
        $manifest["backends"]["appimage"]["fonts"] = @{
          bundle = @(@{ name = "Fixture Sans"; files = @("/nonexistent/GpFixtureSans.ttf"); licenseFile = "/nonexistent/LICENSE" })
        }
      }

      try {
        $context = Get-GpManifestContext -Path $manifestPath
        $logPath = Join-Path $script:packageConfig.OutputPaths.LogRoot "pester-appimage-package-fonts-conflict.log"
        $message = $null
        try {
          Invoke-GpAppImagePackage -Context $context -LogPath $logPath | Out-Null
        } catch {
          $message = $_.Exception.Message
        }
        Assert-GpMatch -Actual ([string]$message) -Pattern "already has one" -Message "Bundling fonts should not silently replace the app's own fonts.conf."
      } finally {
        if (Test-Path $manifestPath) {
          Remove-Item -Force $manifestPath
        }
      }
    }

    It "warns while packaging when the stage bundles cairo but no font, and not when fonts are bundled" {
      # Packaging only copies the library; ldd sees it at validation, which this test doesn't run.
      $stagedCairo = Join-Path $script:packageConfig.StageRoot "runtime/lib/libcairo.so.2"
      Set-Content -Path $stagedCairo -Value "fixture cairo" -Encoding ascii
      $fontSourceRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-appimage-fontgap-" + [guid]::NewGuid().ToString("N"))
      New-Item -ItemType Directory -Force -Path $fontSourceRoot | Out-Null
      $fontPath = Join-Path $fontSourceRoot "GpFixtureSans.ttf"
      $licensePath = Join-Path $fontSourceRoot "LICENSE"
      Set-Content -Path $fontPath -Value "not a font" -Encoding ascii
      Set-Content -Path $licensePath -Value "Fixture font license" -Encoding ascii
      $bundledManifestPath = New-GpSiblingManifest {
        param($manifest)
        $manifest["backends"]["appimage"]["fonts"] = @{
          bundle = @(@{ name = "Fixture Sans"; files = @($fontPath); licenseFile = $licensePath })
        }
      }
      $stagedFontConfig = Join-Path $script:packageConfig.StageRoot "runtime/etc/fonts/fonts.conf"
      $stagedFontConfigAside = "$stagedFontConfig.pester-aside"
      try {
        $logPath = Join-Path $script:packageConfig.OutputPaths.LogRoot "pester-appimage-package-fontgap.log"
        $warnings = $null
        Invoke-GpAppImagePackage -Context $script:packageContext -LogPath $logPath -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
        $gapWarnings = @($warnings | Where-Object { "$_" -like "*bundles libcairo.so.2 but no font file*" })
        Assert-GpEqual -Actual $gapWarnings.Count -Expected 1 -Message ("Packaging should warn once about cairo without a font. Warnings: " + (@($warnings) -join " | "))
        Assert-GpMatch -Actual (Get-Content -Raw -Path $logPath) -Pattern "WARNING: the AppImage bundles libcairo\.so\.2 but no font file" -Message "The package log should carry the font-gap warning."

        # The fixture stages a fonts.conf of its own, which bundling fonts refuses to replace.
        Move-Item -LiteralPath $stagedFontConfig -Destination $stagedFontConfigAside
        $bundledLogPath = Join-Path $script:packageConfig.OutputPaths.LogRoot "pester-appimage-package-fontgap-bundled.log"
        $warnings = $null
        Invoke-GpAppImagePackage -Context (Get-GpManifestContext -Path $bundledManifestPath) -LogPath $bundledLogPath -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
        Assert-GpEqual -Actual @($warnings | Where-Object { "$_" -like "*no font file*" }).Count -Expected 0 -Message "With fonts.bundle set, packaging should not warn."
        Assert-GpTrue -Condition ((Get-Content -Raw -Path $bundledLogPath) -notmatch "no font file") -Message "With fonts.bundle set, the package log should not carry the warning."
      } finally {
        Remove-Item -Force $stagedCairo -ErrorAction SilentlyContinue
        if (Test-Path $stagedFontConfigAside) {
          Move-Item -LiteralPath $stagedFontConfigAside -Destination $stagedFontConfig -Force
        }
        foreach ($path in @($bundledManifestPath, $fontSourceRoot)) {
          if (Test-Path $path) {
            Remove-Item -Recurse -Force $path
          }
        }
      }
    }

    It "can emit updater metadata and a feed sidecar when updates are enabled" {
      $manifestPath = New-GpSiblingManifest {
        param($manifest)
        $manifest["updates"] = @{
          enabled = $true
          provider = "github-release-feed"
          channel = "stable"
          github = @{
            owner = "example-org"
            repo = "sample-gnustep-linux-app"
            tagPattern = "v{version}"
          }
        }
        $manifest["backends"]["appimage"]["updates"] = @{
          feedUrl = "https://example.invalid/updates/linux/stable.json"
          embedUpdateInformation = $true
          releaseSelector = "latest"
        }
      }

      try {
        $context = Get-GpManifestContext -Path $manifestPath
        $logPath = Join-Path $script:packageConfig.OutputPaths.LogRoot "pester-appimage-package-updates.log"
        $result = Invoke-GpAppImagePackage -Context $context -LogPath $logPath
        $metadata = Get-GpJsonFile -Path $result.MetadataPath

        Assert-GpTrue -Condition (Test-Path $result.UpdateRuntimeConfigPath) -Message "Update-enabled AppImage packaging should bundle a runtime updater config."
        Assert-GpTrue -Condition (Test-Path $result.UpdateFeedPath) -Message "Update-enabled AppImage packaging should emit an update feed sidecar."
        Assert-GpMatch -Actual $metadata["updates"]["appimage"]["updateInformation"] -Pattern "^gh-releases-zsync\|" -Message "AppImage metadata should record the embedded AppImage update information."
        Assert-GpEqual -Actual $metadata["updates"]["feedUrl"] -Expected "https://example.invalid/updates/linux/stable.json" -Message "AppImage metadata should record the resolved feed URL."
        Assert-GpEqual -Actual $metadata["updates"]["appimage"]["zsyncArtifactName"] -Expected "SampleGNUstepLinuxApp-0.1.0-$(Get-GpHostArchitecture).AppImage.zsync" -Message "AppImage metadata should preserve the configured zsync artifact name even when the active appimagetool build omits the sidecar."
      } finally {
        if (Test-Path $manifestPath) {
          Remove-Item -Force $manifestPath
        }
      }
    }
  }

  Context "Validation" {
    It "extracts the AppImage and validates the mounted structure" {
      Assert-GpTrue -Condition (Test-Path $script:validationResult.ExpandedRoot) -Message "Validation should extract the AppImage contents."
      Assert-GpTrue -Condition (Test-Path (Join-Path $script:validationResult.ExpandedRoot "AppRun")) -Message "Extracted AppImage should contain AppRun."
      Assert-GpTrue -Condition (Test-Path (Join-Path $script:validationResult.ExpandedRoot "sample-gnustep-linux.desktop")) -Message "Extracted AppImage should contain the desktop entry."
      Assert-GpEqual -Actual $script:validationResult.RuntimeClosureMode -Expected "strict" -Message "AppImage validation should enable strict runtime-closure checks by default."
      Assert-GpTrue -Condition (Test-Path $script:validationResult.RuntimeClosureLog) -Message "AppImage validation should emit a runtime-closure log."
    }

    It "satisfies the installed-result contract against the extracted AppImage" {
      $contract = Invoke-GpPackageContractAssertions -Context $script:packageContext -Scope "installed" -Backend "appimage" -RootPath $script:validationResult.ExpandedRoot

      Assert-GpEqual -Actual $contract.HasIssues -Expected $false -Message "Extracted AppImage contents should satisfy the declared installed-result contract."
      Assert-GpMatch -Actual ([string]::Join("`n", @($contract.Lines))) -Pattern "bundled-theme" -Message "Installed-result assertions should include bundled theme checks."
    }

    It "runs the launch-only smoke path through the packaged AppImage" {
      Assert-GpEqual -Actual $script:validationResult.SmokeMode -Expected "launch-only" -Message "The default Linux fixture should use launch-only smoke validation."
      Assert-GpMatch -Actual $script:validationResult.SmokeOutcome -Pattern "process-" -Message "Launch-only smoke validation should succeed through process startup behavior."
      Assert-GpMatch -Actual $script:launchOnlySmokeLogText -Pattern "Sample GNUstep Linux fixture running" -Message "Smoke validation should capture packaged app output."
      Assert-GpTrue -Condition ([string]::IsNullOrWhiteSpace([string]$script:validationResult.SmokeMarkerPath)) -Message "Launch-only smoke validation should not require a marker file."
    }

    It "seeds AppImage app-domain defaults on first launch and preserves later user overrides" {
      $tempHome = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-appimage-defaults-home-" + [guid]::NewGuid().ToString("N"))
      $defaultsRoot = Join-Path $tempHome "GNUstep/Defaults"
      $domainPath = Join-Path $defaultsRoot "com.example.SampleGNUstepLinuxApp.defaults"

      try {
        New-Item -ItemType Directory -Force -Path $defaultsRoot | Out-Null

        $firstRun = Invoke-GpAppImageCapturedTool -FilePath $script:packageResult.AppRunPath -ArgumentList @() -Environment @{
          HOME = $tempHome
        }

        Assert-GpEqual -Actual $firstRun.ExitCode -Expected 0 -Message "AppRun should succeed when seeding packaged app-domain defaults."
        Assert-GpTrue -Condition (Test-Path $domainPath) -Message "First launch should create a persistent app-domain defaults file."
        Assert-GpMatch -Actual (Get-Content -Raw -Path $domainPath) -Pattern 'GSTheme="Adwaita"' -Message "First launch should seed the packaged default theme through GNUstep defaults."
        Assert-GpMatch -Actual (Get-Content -Raw -Path $domainPath) -Pattern 'SampleFirstRunComplete=YES' -Message "First launch should seed boolean defaults."
        Assert-GpMatch -Actual (Get-Content -Raw -Path $domainPath) -Pattern 'SamplePreferredWidth=800' -Message "First launch should seed integer defaults."
        Assert-GpMatch -Actual (Get-Content -Raw -Path $domainPath) -Pattern 'SampleWelcomeText="Packaged sample"' -Message "First launch should seed string defaults."
        Assert-GpMatch -Actual $firstRun.Text -Pattern 'defaults:GSTheme="Adwaita"' -Message "Fixture output should reflect the seeded theme default."
        Assert-GpMatch -Actual $firstRun.Text -Pattern 'defaults:SampleWelcomeText="Packaged sample"' -Message "Fixture output should reflect the seeded app-domain defaults."

        Set-Content -Path $domainPath -Value @(
          'GSTheme="UserTheme"'
          'SampleFirstRunComplete=YES'
          'SamplePreferredWidth=1024'
          'SampleWelcomeText="User override"'
        )

        $secondRun = Invoke-GpAppImageCapturedTool -FilePath $script:packageResult.AppRunPath -ArgumentList @() -Environment @{
          HOME = $tempHome
        }

        Assert-GpEqual -Actual $secondRun.ExitCode -Expected 0 -Message "AppRun should still succeed after the user has already stored defaults."
        Assert-GpMatch -Actual (Get-Content -Raw -Path $domainPath) -Pattern 'GSTheme="UserTheme"' -Message "Second launch should preserve an existing user-selected theme."
        Assert-GpMatch -Actual (Get-Content -Raw -Path $domainPath) -Pattern 'SamplePreferredWidth=1024' -Message "Second launch should preserve existing user overrides."
        Assert-GpMatch -Actual (Get-Content -Raw -Path $domainPath) -Pattern 'SampleWelcomeText="User override"' -Message "Second launch should not overwrite existing string defaults."
        Assert-GpMatch -Actual $secondRun.Text -Pattern 'defaults:GSTheme="UserTheme"' -Message "Fixture output should reflect the preserved user-selected theme."
        Assert-GpMatch -Actual $secondRun.Text -Pattern 'defaults:SampleWelcomeText="User override"' -Message "Fixture output should reflect the preserved user override."
      } finally {
        if (Test-Path $tempHome) {
          Remove-Item -Recurse -Force $tempHome
        }
      }
    }
  }

  Context "Smoke modes" {
    It "builds a marker-file smoke plan with compatibility marker plumbing" {
      $manifestPath = New-GpSiblingManifest {
        param($manifest)
        $manifest["backends"]["appimage"]["smoke"] = @{
          mode = "marker-file"
        }
      }

      try {
        $context = Get-GpManifestContext -Path $manifestPath
        $config = Get-GpAppImageConfig -Context $context
        $plan = Get-GpAppImageSmokePlan -Context $context -Config $config -ValidationRoot $config.OutputPaths.ValidationRoot

        Assert-GpEqual -Actual $plan.Mode -Expected "marker-file" -Message "Marker-file smoke mode should resolve from the manifest."
        Assert-GpMatch -Actual $plan.MarkerPath -Pattern "smoke-marker\.txt$" -Message "Marker-file smoke mode should allocate a smoke marker path."
        Assert-GpEqual -Actual $plan.Environment["GP_APPIMAGE_SMOKE_MARKER_PATH"] -Expected $plan.MarkerPath -Message "Marker-file smoke mode should expose the marker path through an environment variable."
        Assert-GpEqual -Actual @($plan.Arguments) -Expected @($plan.MarkerPath) -Message "Marker-file smoke mode should preserve the compatibility positional marker argument."
      } finally {
        if (Test-Path $manifestPath) {
          Remove-Item -Force $manifestPath
        }
      }
    }

    It "supports marker-file smoke validation as an explicit opt-in mode" {
      $manifestPath = New-GpSiblingManifest {
        param($manifest)
        $manifest["backends"]["appimage"]["smoke"] = @{
          mode = "marker-file"
        }
      }

      try {
        $context = Get-GpManifestContext -Path $manifestPath
        $validationPath = Join-Path $script:packageConfig.OutputPaths.ValidationRoot "pester-appimage-validate-marker.log"
        $result = Invoke-GpAppImageValidation -Context $context -RunSmoke -LogPath $validationPath
        $markerText = Get-Content -Raw -Path $result.SmokeMarkerPath

        Assert-GpEqual -Actual $result.SmokeMode -Expected "marker-file" -Message "Marker-file smoke validation should report its configured mode."
        Assert-GpTrue -Condition (Test-Path $result.SmokeMarkerPath) -Message "Marker-file smoke validation should create the requested marker."
        Assert-GpMatch -Actual $markerText -Pattern "fixture=sample-linux" -Message "Marker-file smoke validation should preserve the fixture marker behavior."
        Assert-GpMatch -Actual $markerText -Pattern "(?m)^path=(\S*/usr/runtime/bin:)?/usr/bin:/bin$" -Message "The smoke launch should get a minimal PATH (after AppRun's own runtime/bin), not the caller's."
        Assert-GpMatch -Actual $markerText -Pattern "(?m)^home=.*smoke-env/home$" -Message "The smoke launch should get a fresh HOME under the validation output."
        Assert-GpMatch -Actual $markerText -Pattern "(?m)^dbus=unix:path=.*no-session-bus$" -Message "The smoke launch should not reach the caller's session bus."
        Assert-GpMatch -Actual $markerText -Pattern "(?m)^gnustep_home=.*smoke-env/home$" -Message "The smoke launch should give GNUstep a fresh home too: gnustep-base ignores HOME."
        if (-not [string]::IsNullOrWhiteSpace($env:DISPLAY)) {
          Assert-GpMatch -Actual $markerText -Pattern "(?m)^wayland=$" -Message "With an X display, the smoke launch should not get the caller's WAYLAND_DISPLAY."
        }
      } finally {
        if (Test-Path $manifestPath) {
          Remove-Item -Force $manifestPath
        }
      }
    }

    It "keeps a smoke launch that only the manifest asked for off the caller's display" {
      foreach ($tool in @("Xvfb", "xauth")) {
        if ($null -eq (Get-Command $tool -ErrorAction SilentlyContinue)) { Set-ItResult -Skipped -Because "$tool isn't installed"; return }
      }
      $manifestPath = New-GpSiblingManifest {
        param($manifest)
        $manifest["backends"]["appimage"]["smoke"] = @{
          mode = "marker-file"
        }
      }
      $saved = @{}
      foreach ($name in @("DISPLAY", "WAYLAND_DISPLAY")) {
        $saved[$name] = [Environment]::GetEnvironmentVariable($name)
      }

      try {
        # Displays that don't exist, standing in for the user's screen.
        [Environment]::SetEnvironmentVariable("DISPLAY", ":987")
        [Environment]::SetEnvironmentVariable("WAYLAND_DISPLAY", "wayland-987")
        $context = Get-GpManifestContext -Path $manifestPath
        $validationPath = Join-Path $script:packageConfig.OutputPaths.ValidationRoot "pester-appimage-validate-automatic.log"
        $result = Invoke-GpAppImageValidation -Context $context -LogPath $validationPath
        $markerText = Get-Content -Raw -Path $result.SmokeMarkerPath

        Assert-GpEqual -Actual $result.SmokeOutcome -Expected "marker-file-created" -Message "The app should really have been launched."
        Assert-GpMatch -Actual $markerText -Pattern "(?m)^display=:\d+$" -Message "The app should get a display."
        Assert-GpTrue -Condition ($markerText -notmatch "987") -Message "The app should not get the caller's X11 or Wayland display."
        Assert-GpMatch -Actual (Get-Content -Raw -Path $validationPath) -Pattern "Private display for the smoke launch" -Message "The log should say which display was used."
        Assert-GpTrue -Condition (-not (Test-Path (Join-Path (Split-Path -Parent $validationPath) "smoke-display"))) -Message "The private display's files should be gone."
      } finally {
        foreach ($name in @($saved.Keys)) {
          [Environment]::SetEnvironmentVariable($name, $saved[$name])
        }
        if (Test-Path $manifestPath) {
          Remove-Item -Force $manifestPath
        }
      }
    }

    It "supports open-file smoke validation with a staged document path" {
      $manifestPath = New-GpSiblingManifest {
        param($manifest)
        $manifest["backends"]["appimage"]["smoke"] = @{
          mode = "open-file"
          documentStageRelativePath = "metadata/smoke/smoke-document.md"
          environment = @{
            GP_FIXTURE_EXPECT_ARG0_BASENAME = "smoke-document.md"
          }
        }
      }

      try {
        $context = Get-GpManifestContext -Path $manifestPath
        $validationPath = Join-Path $script:packageConfig.OutputPaths.ValidationRoot "pester-appimage-validate-open-file.log"
        $result = Invoke-GpAppImageValidation -Context $context -RunSmoke -LogPath $validationPath

        Assert-GpEqual -Actual $result.SmokeMode -Expected "open-file" -Message "Open-file smoke validation should report its configured mode."
        Assert-GpMatch -Actual $result.SmokeDocumentPath -Pattern "metadata[/\\\\]smoke[/\\\\]smoke-document\.md$" -Message "Open-file smoke validation should resolve the staged document path."
      } finally {
        if (Test-Path $manifestPath) {
          Remove-Item -Force $manifestPath
        }
      }
    }

    It "supports custom-arguments smoke validation" {
      $manifestPath = New-GpSiblingManifest {
        param($manifest)
        $manifest["backends"]["appimage"]["smoke"] = @{
          mode = "custom-arguments"
          arguments = @("--smoke-arg")
          environment = @{
            GP_FIXTURE_EXPECT_ARG0 = "--smoke-arg"
          }
        }
      }

      try {
        $context = Get-GpManifestContext -Path $manifestPath
        $validationPath = Join-Path $script:packageConfig.OutputPaths.ValidationRoot "pester-appimage-validate-custom-args.log"
        $result = Invoke-GpAppImageValidation -Context $context -RunSmoke -LogPath $validationPath

        Assert-GpEqual -Actual $result.SmokeMode -Expected "custom-arguments" -Message "Custom-arguments smoke validation should report its configured mode."
        Assert-GpMatch -Actual (Get-Content -Raw -Path $result.SmokeLog) -Pattern "--smoke-arg" -Message "Custom-arguments smoke validation should pass the configured argument to the packaged app."
      } finally {
        if (Test-Path $manifestPath) {
          Remove-Item -Force $manifestPath
        }
      }
    }
  }

  Context "Smoke failure detection" {
    It "fails the smoke launch when the app logs a missing GNUstep tool and keeps running" {
      $manifestPath = New-GpSiblingManifest {
        param($manifest)
        $manifest["backends"]["appimage"]["smoke"] = @{
          mode = "launch-only"
          environment = @{
            GP_FIXTURE_STDERR_LINE = "Unable to find the make_services tool."
          }
        }
      }

      try {
        $context = Get-GpManifestContext -Path $manifestPath
        $validationPath = Join-Path $script:packageConfig.OutputPaths.ValidationRoot "pester-appimage-validate-tool-missing.log"
        $message = $null
        try {
          Invoke-GpAppImageValidation -Context $context -RunSmoke -LogPath $validationPath | Out-Null
        } catch {
          $message = $_.Exception.Message
        }

        Assert-GpTrue -Condition ($null -ne $message) -Message "Smoke validation should fail when the app logs a missing GNUstep tool."
        Assert-GpMatch -Actual $message -Pattern "could not find a runtime component: Unable to find the make_services tool" -Message "The failure should name the reason and the logged line."
      } finally {
        if (Test-Path $manifestPath) {
          Remove-Item -Force $manifestPath
        }
      }
    }

    It "says when a failed smoke launch had no display, and how to run or skip it" {
      $manifestPath = New-GpSiblingManifest {
        param($manifest)
        $manifest["backends"]["appimage"]["smoke"] = @{
          mode = "launch-only"
          environment = @{
            GP_FIXTURE_STDERR_LINE = "Unable to find the make_services tool."
          }
        }
      }
      $saved = @{}
      foreach ($name in @("DISPLAY", "WAYLAND_DISPLAY")) {
        $saved[$name] = [Environment]::GetEnvironmentVariable($name)
      }

      try {
        $context = Get-GpManifestContext -Path $manifestPath
        $validationPath = Join-Path $script:packageConfig.OutputPaths.ValidationRoot "pester-appimage-validate-no-display.log"
        $results = @{}
        foreach ($case in @("none", "x11")) {
          [Environment]::SetEnvironmentVariable("WAYLAND_DISPLAY", $null)
          # A display that does not exist: the hint only looks at whether one is set,
          # and nothing should reach a real screen.
          [Environment]::SetEnvironmentVariable("DISPLAY", $(if ($case -eq "x11") { ":987" } else { $null }))
          $results[$case] = $null
          try {
            Invoke-GpAppImageValidation -Context $context -RunSmoke -LogPath $validationPath | Out-Null
          } catch {
            $results[$case] = $_.Exception.Message
          }
        }

        Assert-GpMatch -Actual $results["none"] -Pattern "could not find a runtime component" -Message "The original failure should still be reported."
        Assert-GpMatch -Actual $results["none"] -Pattern "-RunSmoke was given, but neither DISPLAY nor WAYLAND_DISPLAY is set.*xvfb-run or scripts/run-gui-isolated.sh, or leave out -RunSmoke" -Message "With no display, the failure should say so and how to run or skip the launch."
        Assert-GpTrue -Condition ($results["x11"] -notmatch "neither DISPLAY") -Message "With a display set, the failure should not add the no-display hint."
      } finally {
        foreach ($name in @("DISPLAY", "WAYLAND_DISPLAY")) {
          [Environment]::SetEnvironmentVariable($name, $saved[$name])
        }
        if (Test-Path $manifestPath) {
          Remove-Item -Force $manifestPath
        }
      }
    }

    It "words the no-display hint for how the smoke launch was turned on" {
      Assert-GpTrue -Condition ($null -eq (Get-GpAppImageSmokeDisplayHint -Environment @{ WAYLAND_DISPLAY = "wayland-0" } -RunSmokeRequested $true)) -Message "A Wayland display counts as a display."
      $manifestHint = Get-GpAppImageSmokeDisplayHint -Environment @{ DISPLAY = "" } -ManifestEnabled $true
      Assert-GpMatch -Actual $manifestHint -Pattern "the manifest sets validation.smoke.enabled.*set validation.smoke.enabled to false to skip the launch" -Message "A manifest-enabled smoke should point at the manifest setting."
    }

    It "recognizes GNUstep exception and loader failures in smoke output" {
      foreach ($line in @(
        "*** NSTimer ignoring exception 'NSInternalInconsistencyException' (reason 'x') raised during posting of timer",
        "Problem posting <GSNotification: 0x1> Name: NSApplicationDidFinishLaunchingNotification: <NSException: 0x2> NAME:NSInternalInconsistencyException",
        "Terminating app due to uncaught exception NSRangeException",
        "./app: error while loading shared libraries: libgnustep-gui.so.0.32: cannot open shared object file",
        "Unable to find backend back-0_31"
      )) {
        Assert-GpTrue -Condition ($null -ne (Get-GpAppImageSmokeFailure -Output ("ok`n" + $line + "`nmore"))) -Message "Smoke output should count as a failure: $line"
      }
      Assert-GpTrue -Condition ($null -eq (Get-GpAppImageSmokeFailure -Output "Sample GNUstep Linux fixture running`nFailed to get _NET_WORKAREA")) -Message "Ordinary GNUstep noise should not fail the smoke launch."
      # Without a usable font GNUstep logs both lines; the reason should name the font.
      $fontFailure = Get-GpAppImageSmokeFailure -Output ("ok`nGSHorizontalTypesetter - Glyph generation with no font.`nProblem posting <GSNotification: 0x1> Name: NSMenuDidChangeItemNotification <NSException: 0x2> NAME:NSGenericException REASON:Glyph generation with no font.")
      Assert-GpMatch -Actual ([string]$fontFailure.Reason) -Pattern "no font" -Message "A missing font should be reported as such, not as a generic exception."
    }

    It "stops the smoke process tree and detached processes that carry the smoke's GNUstep home" {
      $gnustepHome = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-smoke-stop-" + [guid]::NewGuid().ToString("N"))
      # A parent with a child, and a detached process (as gdnc and gpbs are)
      # outside the tree that only shares the smoke environment.
      $tree = Start-Process -FilePath "sh" -ArgumentList @("-c", '"sleep 300 & sleep 300"') -PassThru
      $detached = Start-Process -FilePath "setsid" -ArgumentList @("env", "GNUSTEP_HOME=$gnustepHome", "sleep", "300") -PassThru
      $other = Start-Process -FilePath "env" -ArgumentList @("GNUSTEP_HOME=$gnustepHome-other", "sleep", "300") -PassThru
      try {
        Start-Sleep -Milliseconds 500
        $treeIds = @(Get-GpAppImageSmokeProcessIds -RootProcessId $tree.Id)
        Assert-GpTrue -Condition ($treeIds.Count -ge 3) -Message "The tree should include the shell and both sleeps. Found: $($treeIds -join ',')"

        $survivors = @(Stop-GpAppImageSmokeProcess -Process $tree -GnustepHome $gnustepHome)
        Assert-GpEqual -Actual $survivors.Count -Expected 0 -Message "Nothing from the smoke launch should survive."
        foreach ($id in $treeIds) {
          Assert-GpTrue -Condition (-not (Test-GpProcessAlive -ProcessId $id)) -Message "Process $id from the smoke tree should be gone."
        }
        Assert-GpTrue -Condition (-not (Test-GpProcessAlive -ProcessId $detached.Id)) -Message "A detached process with the smoke's GNUstep home should be gone."
        Assert-GpTrue -Condition (Test-GpProcessAlive -ProcessId $other.Id) -Message "A process with a different GNUstep home should be left alone."
      } finally {
        foreach ($process in @($tree, $detached, $other)) {
          Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        }
        & env pkill -f "^sleep 300$" 2>$null
      }
    }

    It "reports no alert panels as an empty list, not as a skipped check" {
      if ([string]::IsNullOrWhiteSpace($env:DISPLAY) -or -not (Get-Command xwininfo -ErrorAction SilentlyContinue)) {
        Set-ItResult -Skipped -Because "it needs an X display and xwininfo"
        return
      }

      $process = Start-Process -FilePath "sleep" -ArgumentList @("5") -PassThru
      try {
        $alerts = Get-GpAppImageSmokeAlertWindows -Process $process -Environment @{ DISPLAY = $env:DISPLAY }
        Assert-GpTrue -Condition ($null -ne $alerts) -Message "A check that ran should return a list, even an empty one."
        Assert-GpEqual -Actual @($alerts).Count -Expected 0 -Message "A process with no windows has no alert panels."
      } finally {
        Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
      }
    }
  }

  Context "Runtime closure validation" {
    It "can fail strict validation when host-resolved libraries are outside the allowlist" {
      $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-appimage-runtime-" + [guid]::NewGuid().ToString("N"))
      $expandedRoot = Join-Path $tempRoot "squashfs-root"
      $binRoot = Join-Path $expandedRoot "usr/bin"
      $logPath = Join-Path $tempRoot "runtime-closure.log"

      New-Item -ItemType Directory -Force -Path $binRoot | Out-Null
      Copy-Item -Force "/bin/ls" (Join-Path $binRoot "fixture-ls")

      $config = [pscustomobject]@{
        Validation = [pscustomobject]@{
          RuntimeClosure = "strict"
          AllowedSystemLibraries = @("libc.so.6")
          AllowedExternalRunpaths = @()
        }
      }

      $threw = $false
      try {
        try {
          Invoke-GpAppImageRuntimeClosureValidation -Config $config -ExpandedRoot $expandedRoot -LogPath $logPath | Out-Null
        } catch {
          $threw = $true
          Assert-GpMatch -Actual $_.Exception.Message -Pattern "runtime-closure validation failed" -Message "Strict runtime validation should fail when external host libraries are not allowlisted."
        }

        Assert-GpTrue -Condition $threw -Message "Strict runtime validation should reject non-allowlisted host libraries."
        Assert-GpMatch -Actual (Get-Content -Raw -Path $logPath) -Pattern "external host library not allowlisted" -Message "Runtime validation logs should explain which host dependency caused the failure."
      } finally {
        if (Test-Path $tempRoot) {
          Remove-Item -Recurse -Force $tempRoot
        }
      }
    }
  }

  Context "Payload limits" {
    It "fails AppImage validation on a forbidden file in the extracted payload" {
      $manifestPath = New-GpSiblingManifest {
        param($manifest)
        $manifest["validation"]["installedResult"] = @{
          forbiddenFiles = @("theme.conf")
        }
      }

      try {
        $context = Get-GpManifestContext -Path $manifestPath
        $validationPath = Join-Path $script:packageConfig.OutputPaths.ValidationRoot "pester-appimage-validate-forbidden.log"
        $message = $null
        try {
          Invoke-GpAppImageValidation -Context $context -LogPath $validationPath | Out-Null
        } catch {
          $message = $_.Exception.Message
        }

        Assert-GpTrue -Condition ($null -ne $message) -Message "A forbidden file in the AppImage should fail validation."
        Assert-GpMatch -Actual (Get-Content -Raw -Path $validationPath) -Pattern "FORBIDDEN theme\.conf -> runtime/config/theme\.conf" -Message "The log should name the forbidden file relative to the payload root."
      } finally {
        if (Test-Path $manifestPath) {
          Remove-Item -Force $manifestPath
        }
      }
    }

    It "fails AppImage validation when the AppImage is over its size budget" {
      $manifestPath = New-GpSiblingManifest {
        param($manifest)
        $manifest["backends"]["appimage"]["validation"] = @{
          maxArtifactBytes = 1024
        }
      }

      try {
        $context = Get-GpManifestContext -Path $manifestPath
        $validationPath = Join-Path $script:packageConfig.OutputPaths.ValidationRoot "pester-appimage-validate-budget.log"
        $message = $null
        try {
          Invoke-GpAppImageValidation -Context $context -LogPath $validationPath | Out-Null
        } catch {
          $message = $_.Exception.Message
        }

        Assert-GpTrue -Condition ($null -ne $message) -Message "An AppImage over its budget should fail validation."
        Assert-GpMatch -Actual $message -Pattern "appimage artifact is .*over the backends\.appimage\.validation\.maxArtifactBytes budget" -Message "The failure should name the budget setting."
      } finally {
        if (Test-Path $manifestPath) {
          Remove-Item -Force $manifestPath
        }
      }
    }
  }
}
