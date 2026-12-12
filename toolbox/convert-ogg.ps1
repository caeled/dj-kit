<#
    convert-ogg.ps1
    Converts every .ogg / .oga file in a folder to .mp3 or .m4a, beside the original.
    Originals are never touched. Files that already have a converted copy are skipped.

    Usage:
        .\convert-ogg.ps1                      -> MP3, this folder only
        .\convert-ogg.ps1 -Format m4a          -> M4A instead
        .\convert-ogg.ps1 -Path D:\Music   -> a different folder
        .\convert-ogg.ps1 -Recurse             -> include subfolders

    Requires ffmpeg on PATH. If it is missing:
        winget install Gyan.FFmpeg
    then open a fresh PowerShell window.
#>
param(
    [ValidateSet('mp3', 'm4a')]
    [string]$Format = 'mp3',

    [string]$Path = '.',

    [switch]$Recurse
)

$ffmpeg = Get-Command ffmpeg -ErrorAction SilentlyContinue
if (-not $ffmpeg) {
    Write-Host "ffmpeg was not found on this machine, and this script needs it." -ForegroundColor Red
    Write-Host "Install it with:  winget install Gyan.FFmpeg"
    Write-Host "Then close this window, open a fresh PowerShell, and run the script again."
    exit 1
}

if ($Recurse) {
    $files = Get-ChildItem -Path $Path -File -Recurse | Where-Object { $_.Extension -in '.ogg', '.oga' }
} else {
    $files = Get-ChildItem -Path $Path -File | Where-Object { $_.Extension -in '.ogg', '.oga' }
}

if (-not $files) {
    Write-Host "No .ogg files found in $((Resolve-Path $Path).Path)."
    exit 0
}

$done = 0; $skipped = 0; $failed = 0

foreach ($f in $files) {
    $out = [System.IO.Path]::ChangeExtension($f.FullName, $Format)

    if (Test-Path $out) {
        Write-Host "Skip (already converted): $($f.Name)"
        $skipped++
        continue
    }

    if ($Format -eq 'mp3') {
        # VBR ~190 kbps, the usual sweet spot for music
        $ffArgs = @('-hide_banner', '-loglevel', 'error', '-i', $f.FullName,
                    '-vn', '-codec:a', 'libmp3lame', '-q:a', '2', $out)
    } else {
        # AAC at 192 kbps
        $ffArgs = @('-hide_banner', '-loglevel', 'error', '-i', $f.FullName,
                    '-vn', '-codec:a', 'aac', '-b:a', '192k', $out)
    }

    & ffmpeg @ffArgs
    if ($LASTEXITCODE -eq 0 -and (Test-Path $out)) {
        Write-Host "Converted: $($f.Name)  ->  $([System.IO.Path]::GetFileName($out))"
        $done++
    } else {
        Write-Host "FAILED: $($f.Name)" -ForegroundColor Red
        if (Test-Path $out) { Remove-Item $out -Force }
        $failed++
    }
}

Write-Host ""
Write-Host "Done. Converted: $done   Skipped: $skipped   Failed: $failed"
