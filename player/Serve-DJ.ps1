# Serve-DJ.ps1 - a tiny local web server for the DJ folder.
#
# Why: YouTube's embedded player refuses pages opened as plain files
# (Error 153) - the page needs a web address to introduce itself with.
# Run this in the DJ folder and it serves the folder at
# http://127.0.0.1:8945/ and opens the player in your browser.
# Nothing leaves this machine. Close the window (or press Ctrl+C) to stop.

param([int]$Port = 8945)

$Root = $PSScriptRoot
if (-not $Root) { $Root = (Get-Location).Path }
$RootFull = [IO.Path]::GetFullPath($Root)

# Find the player page in this folder. On Steven's disk it is named
# "Folder Player.html" (with a space); accept that or the hyphenated name.
$PlayerName = $null
foreach ($name in @('folder-player.html', 'Folder Player.html')) {
  if (Test-Path -LiteralPath (Join-Path $Root $name) -PathType Leaf) { $PlayerName = $name; break }
}
if (-not $PlayerName) {
  $anyHtml = Get-ChildItem -LiteralPath $Root -Filter *.html -File | Select-Object -First 1
  if ($anyHtml) { $PlayerName = $anyHtml.Name }
}
if (-not $PlayerName) {
  Write-Host ""
  Write-Host "No player page (.html) found in $Root"
  Write-Host "Put Serve-DJ.ps1 and Serve-DJ.cmd in the DJ folder, next to the player page."
  Write-Host ""
  return
}
$PlayerPath = '/' + [Uri]::EscapeDataString($PlayerName)

$Mime = @{
  '.html' = 'text/html; charset=utf-8'
  '.htm'  = 'text/html; charset=utf-8'
  '.css'  = 'text/css'
  '.js'   = 'text/javascript'
  '.json' = 'application/json'
  '.xspf' = 'application/xspf+xml'
  '.mp3'  = 'audio/mpeg'
  '.m4a'  = 'audio/mp4'
  '.ogg'  = 'audio/ogg'
  '.oga'  = 'audio/ogg'
  '.wma'  = 'audio/x-ms-wma'
  '.png'  = 'image/png'
  '.jpg'  = 'image/jpeg'
  '.jpeg' = 'image/jpeg'
  '.gif'  = 'image/gif'
  '.svg'  = 'image/svg+xml'
  '.txt'  = 'text/plain; charset=utf-8'
  '.md'   = 'text/plain; charset=utf-8'
}

function Send-Text($Stream, [int]$Code, [string]$Text, [string]$Body) {
  $bytes = [Text.Encoding]::UTF8.GetBytes($Body)
  $head = "HTTP/1.1 $Code $Text`r`nContent-Type: text/plain; charset=utf-8`r`nContent-Length: $($bytes.Length)`r`nConnection: close`r`n`r`n"
  $hb = [Text.Encoding]::ASCII.GetBytes($head)
  $Stream.Write($hb, 0, $hb.Length)
  $Stream.Write($bytes, 0, $bytes.Length)
  $Stream.Flush()
}

# If the server is already running on the port (an earlier window), just
# open the player there instead of failing on the busy port.
try {
  $probe = Invoke-WebRequest -Uri "http://127.0.0.1:$Port$PlayerPath" -UseBasicParsing -TimeoutSec 2
  if ($probe.StatusCode -eq 200) {
    Write-Host ""
    Write-Host "The DJ server is already running on port $Port - opening the player there."
    Write-Host "That first window is the server. Close it when you want it stopped."
    Write-Host ""
    Start-Process "http://127.0.0.1:$Port$PlayerPath"
    return
  }
} catch { }

# Otherwise take the first free port from a short list.
$listener = $null
foreach ($tryPort in @($Port, $Port + 1, $Port + 2)) {
  try {
    $candidate = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, $tryPort)
    $candidate.Start()
    $listener = $candidate
    $Port = $tryPort
    break
  } catch {
    Write-Host "Port $tryPort is busy - trying the next one."
  }
}
if (-not $listener) {
  Write-Host ""
  Write-Host "Ports $Port through $($Port + 2) are all busy, and none of them is the DJ server."
  Write-Host "Close whatever is using them, or run:  .\Serve-DJ.ps1 -Port 8950"
  Write-Host ""
  return
}
$url = "http://127.0.0.1:$Port$PlayerPath"
Write-Host ""
Write-Host "DJ folder is being served at http://127.0.0.1:$Port/"
Write-Host "Opening the player: $url"
Write-Host "Keep this window open while you play. Close it to stop the server."
Write-Host ""
Start-Process $url

try {
  while ($true) {
    $client = $listener.AcceptTcpClient()
    try {
      $client.ReceiveTimeout = 15000
      $stream = $client.GetStream()
      $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::ASCII)
      $line = $reader.ReadLine()
      if ($line) {
        $range = $null
        while ($true) {
          $h = $reader.ReadLine()
          if ([string]::IsNullOrEmpty($h)) { break }
          if ($h -match '^Range:\s*bytes=(\d*)-(\d*)') { $range = @($Matches[1], $Matches[2]) }
        }
        $parts = $line.Split(' ')
        $rawPath = $parts[1]
        $pathOnly = ($rawPath -split '\?')[0]
        $rel = [Uri]::UnescapeDataString($pathOnly).TrimStart('/')
        if ($rel -eq '') { $rel = $PlayerName }
        $full = [IO.Path]::GetFullPath((Join-Path $Root $rel))
        if (-not $full.StartsWith($RootFull, [StringComparison]::OrdinalIgnoreCase)) {
          Send-Text $stream 403 'Forbidden' 'Forbidden'
        } elseif (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
          Send-Text $stream 404 'Not Found' ('Not found: ' + $rel)
        } else {
          $ext = [IO.Path]::GetExtension($full).ToLower()
          $type = $Mime[$ext]
          if (-not $type) { $type = 'application/octet-stream' }
          $fs = [IO.File]::OpenRead($full)
          try {
            $len = $fs.Length
            $start = [int64]0
            $end = $len - 1
            $code = 200
            $text = 'OK'
            $rangeHead = ''
            if ($range) {
              if ($range[0] -ne '') { $start = [int64]$range[0] }
              if ($range[1] -ne '') { $end = [int64]$range[1] }
              if ($end -ge $len) { $end = $len - 1 }
              $code = 206
              $text = 'Partial Content'
              $rangeHead = "Content-Range: bytes $start-$end/$len`r`n"
            }
            $count = $end - $start + 1
            $head = "HTTP/1.1 $code $text`r`nContent-Type: $type`r`nContent-Length: $count`r`nAccept-Ranges: bytes`r`nConnection: close`r`n$rangeHead`r`n"
            $hb = [Text.Encoding]::ASCII.GetBytes($head)
            $stream.Write($hb, 0, $hb.Length)
            $fs.Seek($start, [IO.SeekOrigin]::Begin) | Out-Null
            $buf = New-Object byte[] 65536
            $left = $count
            while ($left -gt 0) {
              $want = [Math]::Min([int64]$buf.Length, $left)
              $n = $fs.Read($buf, 0, $want)
              if ($n -le 0) { break }
              $stream.Write($buf, 0, $n)
              $left -= $n
            }
            $stream.Flush()
          } finally { $fs.Close() }
        }
      }
    } catch {
      # One bad request should not kill the server.
    } finally {
      $client.Close()
    }
  }
} finally {
  $listener.Stop()
}
