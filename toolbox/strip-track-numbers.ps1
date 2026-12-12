<#
    strip-track-numbers.ps1
    Removes the leading track number from audio file names in a folder:
        "01 - John & Yoko - Happy Xmas.mp3"   ->  "John & Yoko - Happy Xmas.mp3"
        "01 Jingle Bells.mp3"                 ->  "Jingle Bells.mp3"
        "003 - Darren Hayes - ....mp3"        ->  "Darren Hayes - ....mp3"
        "03. Whitney Houston ....mp3"         ->  "Whitney Houston ....mp3"
        "05- Silver Bells.mp3"                ->  "Silver Bells.mp3"

    Safety, built in:
      * It prints the full plan first and asks before renaming anything.
      * If two files would land on the same name, the later one gets " (2)",
        " (3)", ... added. Nothing is ever overwritten.
      * -WhatIf shows the plan and changes nothing.
      * Only audio files are touched: mp3, m4a, ogg, oga, flac, wav, aac, wma.

    Usage:
        .\strip-track-numbers.ps1                    -> this folder, with plan + prompt
        .\strip-track-numbers.ps1 -Path D:\Music
        .\strip-track-numbers.ps1 -Recurse           -> include subfolders
        .\strip-track-numbers.ps1 -WhatIf            -> preview only
        .\strip-track-numbers.ps1 -Force             -> no prompt

    Watch out: a title that genuinely starts with a number, like
    "12 Days of Christmas.mp3", looks exactly like a track number to any
    script. Read the plan before you say yes - that is what it is for.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$Path = '.',
    [switch]$Recurse,
    [switch]$Force
)

$audioExts = '.mp3', '.m4a', '.ogg', '.oga', '.flac', '.wav', '.aac', '.wma'

if ($Recurse) {
    $files = Get-ChildItem -Path $Path -File -Recurse | Where-Object { $_.Extension.ToLower() -in $audioExts }
} else {
    $files = Get-ChildItem -Path $Path -File | Where-Object { $_.Extension.ToLower() -in $audioExts }
}

# ---- Build the plan -------------------------------------------------------
$plan = @()
$taken = @{}   # lowercased target name -> true

foreach ($f in ($files | Sort-Object Name)) {
    $newBase = $f.BaseName -replace '^\d{1,3}[\s.\-]+', ''
    $newBase = $newBase.Trim()
    if ($newBase -eq '' -or $newBase -eq $f.BaseName) { continue }

    $candidate = $newBase + $f.Extension
    $n = 2
    while ($taken.ContainsKey($candidate.ToLower()) -or
           ((Test-Path (Join-Path $f.DirectoryName $candidate)) -and $candidate -ne $f.Name)) {
        $candidate = "$newBase ($n)" + $f.Extension
        $n++
    }
    $taken[$candidate.ToLower()] = $true
    $plan += [PSCustomObject]@{ File = $f; NewName = $candidate }
}

if (-not $plan) {
    Write-Host "No audio files with leading track numbers found in $((Resolve-Path $Path).Path)."
    exit 0
}

Write-Host "Plan - $($plan.Count) file(s) to rename:"
foreach ($p in $plan) {
    Write-Host "  $($p.File.Name)"
    Write-Host "    -> $($p.NewName)"
}
Write-Host ""

if ($WhatIfPreference) {
    foreach ($p in $plan) {
        Rename-Item -LiteralPath $p.File.FullName -NewName $p.NewName -WhatIf
    }
    Write-Host "Preview only (-WhatIf). Nothing was renamed."
    exit 0
}

if (-not $Force) {
    $answer = Read-Host "Rename these $($plan.Count) file(s)? (y/n)"
    if ($answer -notmatch '^(y|yes)$') {
        Write-Host "Cancelled. Nothing was renamed."
        exit 0
    }
}

# ---- Do it ----------------------------------------------------------------
$done = 0; $failed = 0
foreach ($p in $plan) {
    try {
        Rename-Item -LiteralPath $p.File.FullName -NewName $p.NewName -ErrorAction Stop
        Write-Host "Renamed: $($p.File.Name)  ->  $($p.NewName)"
        $done++
    } catch {
        Write-Host "FAILED: $($p.File.Name) - $($_.Exception.Message)" -ForegroundColor Red
        $failed++
    }
}

Write-Host ""
Write-Host "Done. Renamed: $done   Failed: $failed"
