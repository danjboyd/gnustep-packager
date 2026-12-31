# Downloads that can't hang. Dot-sourced by core.ps1.

# Waits for a task, and gives up after StallSeconds.
function Wait-GpDownloadTask {
  param(
    [Parameter(Mandatory = $true)]
    [System.Threading.Tasks.Task]$Task,
    [Parameter(Mandatory = $true)]
    [int]$StallSeconds
  )

  # WaitAny doesn't throw for a failed task; GetResult below throws its error.
  if ([System.Threading.Tasks.Task]::WaitAny([System.Threading.Tasks.Task[]]@($Task), $StallSeconds * 1000) -lt 0) {
    throw [System.TimeoutException]::new("no data for $StallSeconds seconds")
  }
  return $Task.GetAwaiter().GetResult()
}

# Saves a URL to a file. Invoke-WebRequest has no limit on a transfer that
# stalls, so a build could wait forever. This gives up on an attempt when no
# data arrives for StallSeconds, however long the whole download takes. An
# answer such as 404 isn't tried again.
function Save-GpDownload {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Uri,
    [Parameter(Mandatory = $true)]
    [string]$Path,
    [int]$StallSeconds = 60,
    [int]$Attempts = 3,
    [int]$RetryDelaySeconds = 5
  )

  $partialPath = "$Path.partial"
  for ($attempt = 1; $true; $attempt++) {
    $client = [System.Net.Http.HttpClient]::new()
    $client.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan
    # Some sites, such as Launchpad, refuse a request that names no program.
    $client.DefaultRequestHeaders.UserAgent.ParseAdd("gnustep-packager")
    $response = $null
    $file = $null
    $status = 0
    try {
      $response = Wait-GpDownloadTask -StallSeconds $StallSeconds -Task $client.GetAsync($Uri, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead)
      $status = [int]$response.StatusCode
      if (-not $response.IsSuccessStatusCode) {
        throw "the server answered $status $($response.ReasonPhrase)"
      }
      $stream = Wait-GpDownloadTask -StallSeconds $StallSeconds -Task $response.Content.ReadAsStreamAsync()
      $file = [System.IO.File]::Create($partialPath)
      $buffer = [byte[]]::new(1MB)
      while (($count = Wait-GpDownloadTask -StallSeconds $StallSeconds -Task $stream.ReadAsync($buffer, 0, $buffer.Length)) -gt 0) {
        $file.Write($buffer, 0, $count)
      }
      $file.Dispose()
      [System.IO.File]::Move($partialPath, $Path, $true)
      return
    } catch {
      $reason = $_.Exception.GetBaseException().Message
      $final = $status -ge 400 -and $status -lt 500 -and $status -notin @(408, 429)
      if ($final -or $attempt -ge $Attempts) {
        throw "Couldn't download $Uri after $attempt attempt(s): $reason"
      }
      Write-Warning "Download attempt $attempt of $Attempts failed for ${Uri}: $reason. Trying again." -WarningAction Continue
    } finally {
      if ($null -ne $file) { $file.Dispose() }
      if ($null -ne $response) { $response.Dispose() }
      $client.Dispose()
      Remove-Item -Force -LiteralPath $partialPath -ErrorAction SilentlyContinue
    }
    Start-Sleep -Seconds $RetryDelaySeconds
  }
}
