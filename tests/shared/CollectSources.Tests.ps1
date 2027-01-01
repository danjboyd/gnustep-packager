Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Describe "Collecting the source of bundled libraries" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\\.."))
    . (Join-Path $script:repoRoot "scripts\\lib\\core.ps1")
    $script:collect = Join-Path $script:repoRoot "scripts/collect-sources.ps1"

    # Stands in for the source sites: path and query -> text. Anything else is a 404.
    $probe = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $probe.Start()
    $script:site = "http://127.0.0.1:$($probe.LocalEndpoint.Port)"
    $probe.Stop()
    $script:listener = [System.Net.HttpListener]::new()
    $script:listener.Prefixes.Add("$($script:site)/")
    $script:listener.Start()
    $script:answers = [hashtable]::Synchronized(@{})
    $script:server = Start-ThreadJob -ArgumentList $script:listener, $script:answers -ScriptBlock {
      param($listener, $answers)
      while ($listener.IsListening) {
        try { $context = $listener.GetContext() } catch { return }
        $text = $answers[$context.Request.RawUrl]
        if (-not $context.Request.UserAgent) {
          # As Launchpad does.
          $context.Response.StatusCode = 403
        } elseif ($null -eq $text) {
          $context.Response.StatusCode = 404
        } else {
          $bytes = [System.Text.Encoding]::UTF8.GetBytes($text)
          $context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
        }
        $context.Response.Close()
      }
    }

    function New-GpTestProvenance {
      param([string]$Name, [string]$Backend, [string]$Distribution, [object[]]$Libraries = @(), [string]$Launcher = "abc1234")
      $path = Join-Path $script:root "$Name.provenance.json"
      @{ backend = $Backend; distribution = $Distribution; artifact = @{ name = $Name }; runtimeLibraries = @($Libraries); launcherCommit = $Launcher } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $path
      return $path
    }

    function New-GpTestLibrary {
      param([string]$File, [string]$Package, [string]$Version, [string]$Origin = "installed", [object]$Msys2Build = $null)
      return @{ path = "usr/lib/$File"; origin = $Origin; msys2Build = $Msys2Build; sourcePackage = $(if ($Package) { $Package } else { $null }); sourceVersion = $Version }
    }

    # A toolchain's source archive and SOURCES.json, in a folder of their own.
    function New-GpTestToolchainSources {
      param([scriptblock]$Change = {})
      $folder = Ensure-GpDirectory -Path (Join-Path $script:root "toolchain")
      $top = Join-Path $folder "gnustep-sources-v1-linux"
      $hashes = @{}
      foreach ($path in @("upstream/libs-base.tar.gz", "upstream/libs-gui.tar.gz", "patches/libs-base/0001-a.patch", "recipes/build.sh")) {
        $file = Join-Path $top $path
        Ensure-GpDirectory -Path (Split-Path -Parent $file) | Out-Null
        [System.IO.File]::WriteAllText($file, "content of $path")
        $hashes[$path] = (Get-FileHash -Algorithm SHA256 -LiteralPath $file).Hash.ToLowerInvariant()
      }
      [System.Formats.Tar.TarFile]::CreateFromDirectory($top, "$top.tar", $true)
      Remove-Item -Recurse -Force -LiteralPath $top
      $document = @{
        formatVersion = 1; release = "v1"; target = "linux"; archive = "gnustep-sources-v1-linux.tar"
        recipes = @(@{ path = "recipes/build.sh"; sha256 = $hashes["recipes/build.sh"] })
        inputs = @{
          "libs-base" = @{ path = "upstream/libs-base.tar.gz"; sha256 = $hashes["upstream/libs-base.tar.gz"]; url = "https://example.org/libs-base"; commit = "abc"; license = "LGPL-2.1-or-later"; patches = @(@{ path = "patches/libs-base/0001-a.patch"; sha256 = $hashes["patches/libs-base/0001-a.patch"] }) }
          "libs-gui" = @{ path = "upstream/libs-gui.tar.gz"; sha256 = $hashes["upstream/libs-gui.tar.gz"]; commit = "def" }
        }
        artifacts = @(@{ name = "toolchain.tar.gz"; sha256 = "00"; files = @(
              @{ path = "lib/libgnustep-base.so.1.31.1"; sha256 = "aa"; buildId = "b1"; inputs = @("libs-base") }
              @{ path = "lib/libgnustep-gui.so.0.32.0"; sha256 = "bb"; buildId = "b2"; inputs = @("libs-gui") }
            ) })
      }
      & $Change $document
      $path = Join-Path $folder "SOURCES.json"
      $document | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path
      return $path
    }

    function New-GpTestToolchainLibrary {
      param([string]$File, [string]$Sha256, [string]$BuildId)
      return @{ path = "usr/lib/$File"; origin = "toolchain"; package = "libs-base"; sourcePackage = $null; sourceVersion = $null; msys2Build = $null; sha256 = $Sha256; buildId = $BuildId }
    }

    function Expand-GpTestArchive {
      $target = Ensure-GpDirectory -Path (Join-Path $script:root "unpacked")
      [System.Formats.Tar.TarFile]::ExtractToDirectory($script:archive, $target, $true)
      return Join-Path $target "App-1.0-sources"
    }

    function Invoke-GpTestCollect {
      param([string[]]$Provenance, [switch]$AllowMissing, [string[]]$ToolchainSources = @())
      & $script:collect -ToolchainSources $ToolchainSources -Provenance $Provenance -OutputPath $script:archive -AllowMissing:$AllowMissing -Msys2SourceUrl "$($script:site)/msys2" -LaunchpadUrl "$($script:site)/lp" -DebianSnapshotUrl "$($script:site)/debian" -LauncherUrl "$($script:site)/launcher" 3>$null 6>$null
    }
  }

  AfterAll {
    $script:listener.Stop()
    Remove-Job -Force -Job $script:server
  }

  BeforeEach {
    $script:root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-collect-" + [guid]::NewGuid().ToString("N"))
    Ensure-GpDirectory -Path $script:root | Out-Null
    $script:archive = Join-Path $script:root "App-1.0-sources.tar"
    $script:answers.Clear()
    # The AppImage launcher: its source, and its build script's one download.
    $script:fuseHash = [System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes("fuse"))).ToLowerInvariant()
    $script:answers["/launcher/archive/abc1234.tar.gz"] = "launcher"
    $script:answers["/launcher/raw/abc1234/scripts/common/install-dependencies.sh"] = "cd x`nwget `"$($script:site)/files/fuse-3.tar.xz`"`necho `"$($script:fuseHash)  fuse-3.tar.xz`" | sha256sum -c -`n"
    $script:answers["/files/fuse-3.tar.xz"] = "fuse"
  }

  AfterEach {
    Remove-Item -Recurse -Force -LiteralPath $script:root -ErrorAction SilentlyContinue
  }

  It "takes the exact versions from MSYS2, Launchpad and snapshot.debian.org" {
    $script:answers["/msys2/mingw-w64-cairo-1.18.6-2.src.tar.zst"] = "msys2 cairo"
    $script:answers["/lp/ubuntu/+archive/primary?ws.op=getPublishedSources&exact_match=true&source_name=cairo&version=1.18.0-3build1"] = (@{ entries = @(@{ self_link = "$($script:site)/lp/pub/1" }) } | ConvertTo-Json -Depth 4)
    $script:answers["/lp/pub/1?ws.op=sourceFileUrls"] = (ConvertTo-Json @("$($script:site)/files/cairo_1.18.0.orig.tar.xz", "$($script:site)/files/cairo_1.18.0-3build1.dsc"))
    $script:answers["/files/cairo_1.18.0.orig.tar.xz"] = "ubuntu cairo"
    $script:answers["/files/cairo_1.18.0-3build1.dsc"] = "ubuntu dsc"
    $hash = [System.Convert]::ToHexString([System.Security.Cryptography.SHA1]::HashData([System.Text.Encoding]::UTF8.GetBytes("debian zlib"))).ToLowerInvariant()
    $script:answers["/debian/mr/package/zlib/1.3-1/srcfiles?fileinfo=1"] = (@{ result = @(@{ hash = $hash }); fileinfo = @{ $hash = @(@{ name = "zlib_1.3.orig.tar.gz" }) } } | ConvertTo-Json -Depth 5)
    $script:answers["/debian/file/$hash"] = "debian zlib"

    Invoke-GpTestCollect -Provenance @(
      (New-GpTestProvenance -Name "App.msi" -Backend "msi" -Libraries @((New-GpTestLibrary "libcairo-2.dll" "mingw-w64-cairo" "1.18.6-2" "toolchain"), (New-GpTestLibrary "libcairo-gobject-2.dll" "mingw-w64-cairo" "1.18.6-2")))
      (New-GpTestProvenance -Name "Ubuntu.AppImage" -Backend "appimage" -Distribution "ubuntu 24.04" -Libraries @((New-GpTestLibrary "libcairo.so.2" "cairo" "1.18.0-3build1")))
      (New-GpTestProvenance -Name "Debian.AppImage" -Backend "appimage" -Distribution "debian 13" -Libraries @((New-GpTestLibrary "libz.so.1" "zlib" "1.3-1")))
    )

    $tree = Expand-GpTestArchive
    Get-Content -Raw (Join-Path $tree "msys2/mingw-w64-cairo-1.18.6-2/mingw-w64-cairo-1.18.6-2.src.tar.zst") | Should -Be "msys2 cairo"
    Get-Content -Raw (Join-Path $tree "ubuntu/cairo-1.18.0-3build1/cairo_1.18.0.orig.tar.xz") | Should -Be "ubuntu cairo"
    Get-Content -Raw (Join-Path $tree "ubuntu/cairo-1.18.0-3build1/cairo_1.18.0-3build1.dsc") | Should -Be "ubuntu dsc"
    Get-Content -Raw (Join-Path $tree "debian/zlib-1.3-1/zlib_1.3.orig.tar.gz") | Should -Be "debian zlib"
    $report = Get-Content -Raw (Join-Path $tree "SOURCES.md")
    $report | Should -Match "mingw-w64-cairo 1\.18\.6-2 \(msys2\): libcairo-2\.dll, libcairo-gobject-2\.dll"
    $report | Should -Not -Match "Not in this archive"
    Get-Content -Raw (Join-Path $tree "appimage/type2-runtime-abc1234/type2-runtime-abc1234.tar.gz") | Should -Be "launcher"
    Get-Content -Raw (Join-Path $tree "appimage/type2-runtime-abc1234/fuse-3.tar.xz") | Should -Be "fuse"
    $report | Should -Match "type2-runtime abc1234 \(appimage\): AppImage launcher"
  }

  It "never leaves out an AppImage's launcher without saying so" {
    $unknown = New-GpTestProvenance -Name "Old.AppImage" -Backend "appimage" -Distribution "debian 13" -Launcher ""
    { Invoke-GpTestCollect -Provenance $unknown } | Should -Throw "*launcher at the start of Old.AppImage*"

    $known = New-GpTestProvenance -Name "App.AppImage" -Backend "appimage" -Distribution "debian 13"
    $script:answers["/files/fuse-3.tar.xz"] = "changed"
    { Invoke-GpTestCollect -Provenance $known } | Should -Throw "*AppImage launcher*fuse-3.tar.xz doesn't match its hash*"

    # One download the script can't read must not pass as none.
    $script:answers["/files/fuse-3.tar.xz"] = "fuse"
    $script:answers["/launcher/raw/abc1234/scripts/common/install-dependencies.sh"] += "curl -O https://example.org/other.tar`n"
    { Invoke-GpTestCollect -Provenance $known } | Should -Throw "*AppImage launcher*unknown way*"
  }

  It "stops when a source is missing, and names it" {
    $provenance = New-GpTestProvenance -Name "App.msi" -Backend "msi" -Libraries @(
      (New-GpTestLibrary "gnustep-gui-0.dll" "mingw-w64-gnustep-gui" "0.32.0-7" "toolchain")
      (New-GpTestLibrary "libown.dll")
      (New-GpTestLibrary "libgone.dll" "mingw-w64-gone" "1-1")
      (New-GpTestLibrary "zlib1.dll" "mingw-w64-zlib" "1.3-1")
    )
    $script:answers["/msys2/mingw-w64-zlib-1.3-1.src.tar.zst"] = "zlib"
    # The unpatched source of that version, which must not be taken.
    $script:answers["/msys2/mingw-w64-gnustep-gui-0.32.0-7.src.tar.zst"] = "unpatched"

    { Invoke-GpTestCollect -Provenance $provenance } | Should -Throw "3 source(s) are missing:*No archive was written*"
    Test-Path -LiteralPath $script:archive | Should -BeFalse

    Invoke-GpTestCollect -Provenance $provenance -AllowMissing
    $tree = Expand-GpTestArchive
    @(Get-ChildItem -LiteralPath (Join-Path $tree "msys2")).Name | Should -Be @("mingw-w64-zlib-1.3-1")
    $report = (Get-Content -Raw (Join-Path $tree "SOURCES.md")) -split "## Not in this archive"
    $report[1] | Should -Match "gnustep-gui-0\.dll.*its own patches"
    $report[1] | Should -Match "libown\.dll.*no package"
    $report[1] | Should -Match "libgone\.dll.*404"
  }

  It "takes a toolchain's GNUstep library from MSYS2 only if it is MSYS2's own build" {
    $script:answers["/msys2/mingw-w64-gnustep-base-1.32.0-1.src.tar.zst"] = "stock base"
    $script:answers["/msys2/mingw-w64-gnustep-gui-0.33.0-1.src.tar.zst"] = "stock gui"
    $provenance = New-GpTestProvenance -Name "App.msi" -Backend "msi" -Libraries @(
      (New-GpTestLibrary "gnustep-base-1_32.dll" "mingw-w64-gnustep-base" "1.32.0-1" "toolchain" $true)
      (New-GpTestLibrary "gnustep-gui-0.dll" "mingw-w64-gnustep-gui" "0.33.0-1" "toolchain" $false)
    )

    Invoke-GpTestCollect -Provenance $provenance -AllowMissing

    $tree = Expand-GpTestArchive
    @(Get-ChildItem -LiteralPath (Join-Path $tree "msys2")).Name | Should -Be @("mingw-w64-gnustep-base-1.32.0-1")
    ((Get-Content -Raw (Join-Path $tree "SOURCES.md")) -split "## Not in this archive")[1] | Should -Match "gnustep-gui-0\.dll.*its own patches"
  }

  It "refuses a file name that leads out of the archive, and a wrong hash" {
    $script:answers["/debian/mr/package/a/1/srcfiles?fileinfo=1"] = '{"result": [{"hash": "00"}], "fileinfo": {"00": [{"name": "../../evil"}]}}'
    $script:answers["/debian/mr/package/b/1/srcfiles?fileinfo=1"] = '{"result": [{"hash": "11"}], "fileinfo": {"11": [{"name": "b.tar"}]}}'
    $script:answers["/debian/file/11"] = "changed"
    $provenance = New-GpTestProvenance -Name "App.AppImage" -Backend "appimage" -Distribution "debian 13" -Libraries @((New-GpTestLibrary "liba.so" "a" "1"), (New-GpTestLibrary "libb.so" "b" "1"))

    { Invoke-GpTestCollect -Provenance $provenance } | Should -Throw "*liba.so*unexpected file name*libb.so*doesn't match its hash*"
  }

  It "takes what a toolchain built from its source archive, by hash or build ID" {
    $provenance = New-GpTestProvenance -Name "App.AppImage" -Backend "appimage" -Distribution "ubuntu 24.04" -Libraries @(
      (New-GpTestToolchainLibrary "libgnustep-base.so.1.31" "AA" "")
      # Stripped: another hash, the same build ID.
      (New-GpTestToolchainLibrary "libgnustep-base.so.1.31.1" "changed" "b1")
    )

    Invoke-GpTestCollect -Provenance $provenance -ToolchainSources (New-GpTestToolchainSources)

    $folder = Join-Path (Expand-GpTestArchive) "toolchain/v1-linux"
    Get-Content -Raw (Join-Path $folder "upstream/libs-base.tar.gz") | Should -Be "content of upstream/libs-base.tar.gz"
    @(Get-ChildItem -LiteralPath $folder -Recurse -File).Name | Sort-Object | Should -Be @("0001-a.patch", "build.sh", "libs-base.tar.gz", "SOURCES.json")
    $report = Get-Content -Raw (Join-Path $folder "../../SOURCES.md")
    $report | Should -Match "libs-base abc \(toolchain v1-linux, 1 patch\(es\)\): libgnustep-base\.so\.1\.31, libgnustep-base\.so\.1\.31\.1"
    $report | Should -Not -Match "Not in this archive"
  }

  It "reads a list with commas, as pwsh -File passes it, and names the libraries it took" {
    $provenance = New-GpTestProvenance -Name "App.AppImage" -Backend "appimage" -Distribution "ubuntu 24.04" -Libraries @(New-GpTestToolchainLibrary "libgnustep-base.so.1.31" "aa" "")
    $sources = New-GpTestToolchainSources
    $said = & $script:collect -ToolchainSources "$sources, $sources" -Provenance $provenance -OutputPath $script:archive -Msys2SourceUrl "$($script:site)/msys2" -LaunchpadUrl "$($script:site)/lp" -DebianSnapshotUrl "$($script:site)/debian" -LauncherUrl "$($script:site)/launcher" 6>&1 | Out-String
    $said | Should -Match "Source of GNUstep toolchain .*libs-base"
  }

  It "names a toolchain library that no given toolchain built" {
    $provenance = New-GpTestProvenance -Name "App.AppImage" -Backend "appimage" -Distribution "ubuntu 24.04" -Libraries @((New-GpTestToolchainLibrary "libgnustep-base.so.1.31" "cc" "b9"))
    { Invoke-GpTestCollect -Provenance $provenance } | Should -Throw "*libgnustep-base.so.1.31*-ToolchainSources*"
    { Invoke-GpTestCollect -Provenance $provenance -ToolchainSources (New-GpTestToolchainSources) } | Should -Throw "*libgnustep-base.so.1.31*-ToolchainSources*"
  }

  It "refuses a toolchain source archive that isn't as its SOURCES.json says: <Problem>" -TestCases @(
    @{ Problem = "another hash"; Change = { param($d) $d.inputs["libs-base"].sha256 = "00" }; Message = "*doesn't match its hash*" }
    @{ Problem = "a file that isn't there"; Change = { param($d) $d.inputs["libs-base"].path = "upstream/other.tar.gz" }; Message = "*has no upstream/other.tar.gz*" }
    @{ Problem = "a path that leads out"; Change = { param($d) $d.inputs["libs-base"].path = "../evil" }; Message = "*unexpected path '../evil'*" }
    @{ Problem = "an unknown input"; Change = { param($d) $d.inputs.Remove("libs-base") }; Message = "*has no input 'libs-base'*" }
    @{ Problem = "another format"; Change = { param($d) $d.formatVersion = 2 }; Message = "*formatVersion '2'*" }
    @{ Problem = "no archive"; Change = { param($d) $d.archive = "gone.tar" }; Message = "*needs its archive beside it*" }
  ) {
    param($Problem, $Change, $Message)
    $provenance = New-GpTestProvenance -Name "App.AppImage" -Backend "appimage" -Distribution "ubuntu 24.04" -Libraries @((New-GpTestToolchainLibrary "libgnustep-base.so.1.31" "aa" "b1"))
    $sources = New-GpTestToolchainSources -Change $Change
    { Invoke-GpTestCollect -Provenance $provenance -ToolchainSources $sources } | Should -Throw $Message
    Test-Path -LiteralPath $script:archive | Should -BeFalse
  }
}
