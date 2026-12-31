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
      param([string]$Name, [string]$Backend, [string]$Distribution, [object[]]$Libraries)
      $path = Join-Path $script:root "$Name.provenance.json"
      @{ backend = $Backend; distribution = $Distribution; artifact = @{ name = $Name }; runtimeLibraries = @($Libraries) } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $path
      return $path
    }

    function New-GpTestLibrary {
      param([string]$File, [string]$Package, [string]$Version, [string]$Origin = "installed")
      return @{ path = "usr/lib/$File"; origin = $Origin; sourcePackage = $(if ($Package) { $Package } else { $null }); sourceVersion = $Version }
    }

    function Expand-GpTestArchive {
      $target = Ensure-GpDirectory -Path (Join-Path $script:root "unpacked")
      [System.Formats.Tar.TarFile]::ExtractToDirectory($script:archive, $target, $true)
      return Join-Path $target "App-1.0-sources"
    }

    function Invoke-GpTestCollect {
      param([string[]]$Provenance, [switch]$AllowMissing)
      & $script:collect -Provenance $Provenance -OutputPath $script:archive -AllowMissing:$AllowMissing -Msys2SourceUrl "$($script:site)/msys2" -LaunchpadUrl "$($script:site)/lp" -DebianSnapshotUrl "$($script:site)/debian" 3>$null 6>$null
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

  It "refuses a file name that leads out of the archive, and a wrong hash" {
    $script:answers["/debian/mr/package/a/1/srcfiles?fileinfo=1"] = '{"result": [{"hash": "00"}], "fileinfo": {"00": [{"name": "../../evil"}]}}'
    $script:answers["/debian/mr/package/b/1/srcfiles?fileinfo=1"] = '{"result": [{"hash": "11"}], "fileinfo": {"11": [{"name": "b.tar"}]}}'
    $script:answers["/debian/file/11"] = "changed"
    $provenance = New-GpTestProvenance -Name "App.AppImage" -Backend "appimage" -Distribution "debian 13" -Libraries @((New-GpTestLibrary "liba.so" "a" "1"), (New-GpTestLibrary "libb.so" "b" "1"))

    { Invoke-GpTestCollect -Provenance $provenance } | Should -Throw "*liba.so*unexpected file name*libb.so*doesn't match its hash*"
  }
}
