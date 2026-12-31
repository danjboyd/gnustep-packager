Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Describe "Downloads" {
  BeforeAll {
    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\\.."))
    . (Join-Path $script:repoRoot "scripts\\lib\\core.ps1")

    # Answers one connection per entry: Text is sent as it is, and with Stall
    # the connection then stays open without another byte.
    function Start-GpTestServer {
      param([object[]]$Answers)
      $script:listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
      $script:listener.Start()
      $script:server = Start-ThreadJob -ArgumentList $script:listener, $Answers -ScriptBlock {
        param($listener, $answers)
        $open = @()
        foreach ($answer in $answers) {
          $client = $listener.AcceptTcpClient()
          $stream = $client.GetStream()
          $null = $stream.Read([byte[]]::new(8192), 0, 8192)
          $bytes = [System.Text.Encoding]::ASCII.GetBytes($answer.Text)
          $stream.Write($bytes, 0, $bytes.Length)
          $stream.Flush()
          if ($answer.Stall) { $open += $client } else { $client.Close() }
          "served"
        }
        Start-Sleep -Seconds 60
      }
      return "http://127.0.0.1:$($script:listener.LocalEndpoint.Port)/tool.bin"
    }
  }

  BeforeEach {
    $script:root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-downloads-" + [guid]::NewGuid().ToString("N"))
    Ensure-GpDirectory -Path $script:root | Out-Null
    $script:target = Join-Path $script:root "tool.bin"
    $script:complete = "HTTP/1.1 200 OK`r`nContent-Length: 10`r`nConnection: close`r`n`r`n0123456789"
  }

  AfterEach {
    $script:listener.Stop()
    Remove-Job -Force -Job $script:server
    Remove-Item -Recurse -Force -LiteralPath $script:root -ErrorAction SilentlyContinue
  }

  It "tries again when a transfer stalls partway" {
    $url = Start-GpTestServer -Answers @(
      @{ Text = $script:complete.Substring(0, $script:complete.Length - 6); Stall = $true }
      @{ Text = $script:complete; Stall = $false }
    )
    Save-GpDownload -Uri $url -Path $script:target -StallSeconds 2 -RetryDelaySeconds 0 3>$null
    Get-Content -Raw -LiteralPath $script:target | Should -Be "0123456789"
    @(Get-ChildItem -LiteralPath $script:root).Name | Should -Be @("tool.bin")
  }

  It "gives up with an error that names the URL, and leaves no file" {
    $url = Start-GpTestServer -Answers @(@{ Text = ""; Stall = $true }, @{ Text = ""; Stall = $true })
    { Save-GpDownload -Uri $url -Path $script:target -StallSeconds 1 -Attempts 2 -RetryDelaySeconds 0 3>$null } |
      Should -Throw "*$url after 2 attempt(s): no data for 1 seconds*"
    @(Get-ChildItem -LiteralPath $script:root).Count | Should -Be 0
  }

  It "doesn't try again when the file isn't there" {
    $url = Start-GpTestServer -Answers @(@{ Text = "HTTP/1.1 404 Not Found`r`nContent-Length: 0`r`nConnection: close`r`n`r`n"; Stall = $false })
    { Save-GpDownload -Uri $url -Path $script:target -StallSeconds 10 -RetryDelaySeconds 0 } |
      Should -Throw "*$url after 1 attempt(s): the server answered 404*"
  }
}
