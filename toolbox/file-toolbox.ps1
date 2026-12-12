<#
    file-toolbox.ps1
    One small window holding the five tools:

      1. Convert OGG + WMA - every .ogg / .oga / .wma in a folder becomes
                        .mp3 or .m4a (needs ffmpeg; originals never touched)
      2. Strip Track Numbers - removes leading track numbers from audio
                        file names, shows the plan, asks before renaming,
                        never overwrites (collisions get " (2)", " (3)"...)
      3. Library Link Check - reads a text file of web addresses, one per
                        line, checks each ONCE, and writes results to
                        library-link-results.csv as it goes, so stopping
                        mid-run loses nothing. Skip / Max let you work in
                        chunks, same as the original script.
      4. Build XSPF Playlist - writes a .xspf playlist of every audio file
                        in a folder, relative locations and titles taken
                        from the file names, ready for the Folder Player
                        or VLC.
      5. Speaker Switcher - lists the active Windows playback devices
                        (Bluetooth ones are tagged) and sets the chosen
                        one as the Windows sound output for all roles.
                        Pair the speaker in Windows first; this tool is
                        the nearer handle on the switch.

    Run it the same way as the other scripts:
        .\file-toolbox_2026-12-11.ps1
    Plain ASCII throughout, on purpose.
#>

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# ---------------------------------------------------------------- helpers
$script:LogBox = $null
function Log([string]$text) {
    $script:LogBox.AppendText($text + [Environment]::NewLine)
    [System.Windows.Forms.Application]::DoEvents()
}

# ------------------------------------------------------------- tool 1: convert
function Convert-OggFiles([string]$folder, [string]$format, [bool]$recurse) {
    if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) {
        Log "ffmpeg was not found on this machine, and the converter needs it."
        Log "Install it with:  winget install Gyan.FFmpeg"
        Log "Then close this window, reopen PowerShell, and run the toolbox again."
        return
    }
    if ($recurse) {
        $files = Get-ChildItem -Path $folder -File -Recurse | Where-Object { $_.Extension -in '.ogg', '.oga', '.wma' }
    } else {
        $files = Get-ChildItem -Path $folder -File | Where-Object { $_.Extension -in '.ogg', '.oga', '.wma' }
    }
    if (-not $files) { Log "No .ogg or .wma files found in $folder."; return }

    $done = 0; $skipped = 0; $failed = 0
    foreach ($f in $files) {
        $out = [System.IO.Path]::ChangeExtension($f.FullName, $format)
        if (Test-Path $out) { Log "Skip (already converted): $($f.Name)"; $skipped++; continue }
        if ($format -eq 'mp3') {
            $ffArgs = @('-hide_banner', '-loglevel', 'error', '-i', $f.FullName, '-vn', '-codec:a', 'libmp3lame', '-q:a', '2', $out)
        } else {
            $ffArgs = @('-hide_banner', '-loglevel', 'error', '-i', $f.FullName, '-vn', '-codec:a', 'aac', '-b:a', '192k', $out)
        }
        & ffmpeg @ffArgs
        if ($LASTEXITCODE -eq 0 -and (Test-Path $out)) {
            Log "Converted: $($f.Name)  ->  $([System.IO.Path]::GetFileName($out))"; $done++
        } else {
            Log "FAILED: $($f.Name)"; if (Test-Path $out) { Remove-Item $out -Force }; $failed++
        }
        [System.Windows.Forms.Application]::DoEvents()
    }
    Log "Convert done. Converted: $done   Skipped: $skipped   Failed: $failed"
}

# ------------------------------------------------- tool 2: strip track numbers
function Get-StripPlan([string]$folder, [bool]$recurse) {
    $audioExts = '.mp3', '.m4a', '.ogg', '.oga', '.flac', '.wav', '.aac', '.wma'
    if ($recurse) {
        $files = Get-ChildItem -Path $folder -File -Recurse | Where-Object { $_.Extension.ToLower() -in $audioExts }
    } else {
        $files = Get-ChildItem -Path $folder -File | Where-Object { $_.Extension.ToLower() -in $audioExts }
    }
    $plan = @()
    $taken = @{}
    foreach ($f in ($files | Sort-Object Name)) {
        $newBase = ($f.BaseName -replace '^\d{1,3}[\s.\-]+', '').Trim()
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
    return $plan
}

function Strip-TrackNumbers([string]$folder, [bool]$recurse) {
    $plan = Get-StripPlan $folder $recurse
    if (-not $plan) { Log "No audio files with leading track numbers found in $folder."; return }
    Log "Plan - $($plan.Count) file(s) to rename:"
    foreach ($p in $plan) { Log "  $($p.File.Name)  ->  $($p.NewName)" }
    $answer = [System.Windows.Forms.MessageBox]::Show(
        "Rename these $($plan.Count) file(s)? The full plan is in the log.",
        "Strip Track Numbers", 'YesNo', 'Question')
    if ($answer -ne 'Yes') { Log "Cancelled. Nothing was renamed."; return }
    $done = 0; $failed = 0
    foreach ($p in $plan) {
        try {
            Rename-Item -LiteralPath $p.File.FullName -NewName $p.NewName -ErrorAction Stop
            Log "Renamed: $($p.File.Name)  ->  $($p.NewName)"; $done++
        } catch {
            Log "FAILED: $($p.File.Name) - $($_.Exception.Message)"; $failed++
        }
        [System.Windows.Forms.Application]::DoEvents()
    }
    Log "Strip done. Renamed: $done   Failed: $failed"
}

# ------------------------------------------------------ tool 3: link check
# Faithful port of Check-LibraryLinks.ps1 (2026-12-10): GET with a browser
# user-agent, 10-second timeout, same Result words, same CSV shape.
function Check-Links([string]$listFile, [int]$skip, [int]$max) {
    if (-not (Test-Path $listFile)) { Log "List not found: $listFile"; return }
    $urls = Get-Content $listFile | Where-Object { $_ -match '^\s*https?://' } | ForEach-Object { $_.Trim() }
    $total = $urls.Count
    if ($skip -gt 0) { $urls = $urls | Select-Object -Skip $skip }
    if ($max -gt 0)  { $urls = $urls | Select-Object -First $max }
    if (-not $urls) { Log "Nothing to check after Skip/Max."; return }

    $csvPath = Join-Path $PSScriptRoot 'library-link-results.csv'
    Log "Checking $($urls.Count) of $total addresses (skip $skip). One at a time. Results: $csvPath"

    $headers = @{ 'User-Agent' = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36' }
    $done = 0; $okCount = 0
    $tally = @{}
    foreach ($url in $urls) {
        $done++
        $status = ''
        $note = ''
        try {
            $resp = Invoke-WebRequest -Uri $url -Method Get -Headers $headers -TimeoutSec 10 -MaximumRedirection 5 -UseBasicParsing
            $status = [int]$resp.StatusCode
            if ($status -ge 200 -and $status -lt 400) { $note = 'ok'; $okCount++ } else { $note = 'answered' }
        } catch {
            $ex = $_.Exception
            if ($ex.Response) {
                try { $status = [int]$ex.Response.StatusCode } catch { $status = '' }
                if ($status -eq 404 -or $status -eq 410) { $note = 'DEAD' }
                elseif ($status -eq 401 -or $status -eq 403 -or $status -eq 429) { $note = 'walled' }
                elseif ($status -ge 500) { $note = 'server-error' }
                else { $note = 'http-other' }
            } else {
                $status = ''
                $note = 'unreachable: ' + $ex.Message.Split([Environment]::NewLine)[0]
                if ($note.Length -gt 120) { $note = $note.Substring(0, 120) }
            }
        }
        if ($tally.ContainsKey($note)) { $tally[$note]++ } else { $tally[$note] = 1 }
        $row = [PSCustomObject]@{ Url = $url; Status = $status; Result = $note }
        $row | Export-Csv -Path $csvPath -NoTypeInformation -Append -Encoding UTF8
        if ($done % 20 -eq 0 -or $done -eq $urls.Count) {
            Log ("{0}/{1} checked - {2} fine so far" -f $done, $urls.Count, $okCount)
        }
        [System.Windows.Forms.Application]::DoEvents()
    }
    $parts = $tally.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name): $($_.Value)" }
    Log ("Link check done. " + ($parts -join '   '))
    Log "Sort the CSV by the Result column: DEAD is the column that matters."
}

# ------------------------------------------------- tool 4: build XSPF playlist
function Escape-Xml([string]$s) {
    $s = $s -replace '&', '&amp;'
    $s = $s -replace '<', '&lt;'
    $s = $s -replace '>', '&gt;'
    $s = $s -replace '"', '&quot;'
    $s = $s -replace "'", '&apos;'
    return $s
}

function Build-XspfPlaylist([string]$folder, [string]$name, [bool]$recurse) {
    $audioExts = '.mp3', '.m4a', '.ogg', '.oga', '.flac', '.wav', '.aac', '.wma'
    if ($recurse) {
        $files = Get-ChildItem -Path $folder -File -Recurse | Where-Object { $_.Extension.ToLower() -in $audioExts }
    } else {
        $files = Get-ChildItem -Path $folder -File | Where-Object { $_.Extension.ToLower() -in $audioExts }
    }
    $files = @($files | Sort-Object FullName)
    if (-not $files) { Log "No audio files found in $folder."; return }
    if ($name.Trim() -eq '') { $name = Split-Path $folder -Leaf }
    $outPath = Join-Path $folder ($name + '.xspf')
    if (Test-Path $outPath) {
        $answer = [System.Windows.Forms.MessageBox]::Show(
            "$outPath already exists. Overwrite it?", 'Build Playlist', 'YesNo', 'Question')
        if ($answer -ne 'Yes') { Log "Cancelled. Playlist not written."; return }
    }
    $base = $folder.TrimEnd('\')
    $lines = @()
    $lines += '<?xml version="1.0" encoding="UTF-8"?>'
    $lines += '<playlist xmlns="http://xspf.org/ns/0/" version="1">'
    $lines += '  <title>' + (Escape-Xml $name) + '</title>'
    $lines += '  <trackList>'
    foreach ($f in $files) {
        $rel = $f.FullName.Substring($base.Length).TrimStart('\')
        $loc = ($rel -split '\\' | ForEach-Object { [System.Uri]::EscapeDataString($_) }) -join '/'
        $title = [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
        $lines += '    <track>'
        $lines += '      <location>' + $loc + '</location>'
        $lines += '      <title>' + (Escape-Xml $title) + '</title>'
        $lines += '    </track>'
        [System.Windows.Forms.Application]::DoEvents()
    }
    $lines += '  </trackList>'
    $lines += '</playlist>'
    Set-Content -Path $outPath -Value $lines -Encoding UTF8
    Log "Playlist written: $outPath ($($files.Count) tracks, titled '$name')"
}

# ------------------------------------------------- tool 5: speaker switcher
# Listing reads the Windows audio endpoint registry. Setting the default
# uses the IPolicyConfig COM interface - the standard route scripts use,
# since Windows offers no cmdlet for it. Fails soft: errors land in the log.
$script:PolicyConfigCode = @'
using System;
using System.Runtime.InteropServices;
[ComImport, Guid("870af99c-171d-4f9e-af0d-e63df40c2bc9"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IPolicyConfig {
    [PreserveSig] int GetMixFormat(string pszDeviceName, IntPtr ppFormat);
    [PreserveSig] int GetDeviceFormat(string pszDeviceName, int bDefault, IntPtr ppFormat);
    [PreserveSig] int ResetDeviceFormat(string pszDeviceName);
    [PreserveSig] int SetDeviceFormat(string pszDeviceName, IntPtr pEndpointFormat, IntPtr pMixFormat);
    [PreserveSig] int GetProcessingPeriod(string pszDeviceName, int bDefault, IntPtr pmftDefaultPeriod, IntPtr pmftMinimumPeriod);
    [PreserveSig] int SetProcessingPeriod(string pszDeviceName, IntPtr pmftPeriod);
    [PreserveSig] int GetShareMode(string pszDeviceName, IntPtr pMode);
    [PreserveSig] int GetPropertyValue(string pszDeviceName, IntPtr key, IntPtr pv);
    [PreserveSig] int SetPropertyValue(string pszDeviceName, IntPtr key, IntPtr pv);
    [PreserveSig] int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string wszDeviceId, int eRole);
    [PreserveSig] int SetEndpointVisibility(string pszDeviceId, int bVisible);
}
[ComImport, Guid("f8679f50-850a-41cf-9c72-430f290290c8")]
class PolicyConfigClient { }
public static class AudioSwitcher {
    public static void SetDefault(string deviceId) {
        IPolicyConfig policy = (IPolicyConfig)(new PolicyConfigClient());
        Marshal.ThrowExceptionForHR(policy.SetDefaultEndpoint(deviceId, 0));
        Marshal.ThrowExceptionForHR(policy.SetDefaultEndpoint(deviceId, 1));
        Marshal.ThrowExceptionForHR(policy.SetDefaultEndpoint(deviceId, 2));
    }
}
'@

$script:PlaybackDevices = @()

function Get-PlaybackDevices {
    $devices = @()
    $renderKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render'
    foreach ($sub in (Get-ChildItem $renderKey -ErrorAction SilentlyContinue)) {
        $self = Get-ItemProperty -Path $sub.PSPath -ErrorAction SilentlyContinue
        if (-not $self -or $self.DeviceState -ne 1) { continue }   # 1 = active
        $props = Get-ItemProperty -Path ($sub.PSPath + '\Properties') -ErrorAction SilentlyContinue
        if (-not $props) { continue }
        $short = $props.'{a45c254e-df1c-4efd-8020-67d146a850e0},2'
        $prod  = $props.'{b3f8fa53-0004-438e-9003-51a46e139bfc},2'
        $bus   = $props.'{b3f8fa53-0004-438e-9003-51a46e139bfc},6'
        $parts = @()
        if ($short) { $parts += $short }
        if ($prod -and $prod -ne $short) { $parts += $prod }
        if (-not $parts) { $parts += $sub.PSChildName }
        $name = $parts -join ' - '
        if ($bus -match 'BTHENUM|BthA2dp|Bluetooth') { $name += '  [Bluetooth]' }
        $devices += [PSCustomObject]@{ Name = $name; Id = ('{0.0.0.00000000}.' + $sub.PSChildName) }
    }
    return @($devices | Sort-Object Name)
}

function Set-DefaultPlaybackDevice([string]$deviceId) {
    if (-not ([System.Management.Automation.PSTypeName]'AudioSwitcher').Type) {
        Add-Type -TypeDefinition $script:PolicyConfigCode -Language CSharp -ErrorAction Stop
    }
    [AudioSwitcher]::SetDefault($deviceId)
}

# ---------------------------------------------------------------- the form
$form = New-Object System.Windows.Forms.Form
$form.Text = 'File Toolbox'
$form.Size = New-Object System.Drawing.Size(760, 790)
$form.StartPosition = 'CenterScreen'

$lblFolder = New-Object System.Windows.Forms.Label
$lblFolder.Text = 'Folder:'
$lblFolder.Location = New-Object System.Drawing.Point(12, 14)
$lblFolder.AutoSize = $true
$form.Controls.Add($lblFolder)

$txtFolder = New-Object System.Windows.Forms.TextBox
$txtFolder.Location = New-Object System.Drawing.Point(60, 11)
$txtFolder.Size = New-Object System.Drawing.Size(580, 23)
$txtFolder.Text = (Get-Location).Path
$form.Controls.Add($txtFolder)

$btnBrowse = New-Object System.Windows.Forms.Button
$btnBrowse.Text = 'Browse...'
$btnBrowse.Location = New-Object System.Drawing.Point(648, 9)
$btnBrowse.Size = New-Object System.Drawing.Size(84, 27)
$form.Controls.Add($btnBrowse)

# --- convert group
$grpConvert = New-Object System.Windows.Forms.GroupBox
$grpConvert.Text = '1. Convert OGG + WMA to MP3 or M4A (uses the folder above)'
$grpConvert.Location = New-Object System.Drawing.Point(12, 48)
$grpConvert.Size = New-Object System.Drawing.Size(720, 64)
$form.Controls.Add($grpConvert)

$radMp3 = New-Object System.Windows.Forms.RadioButton
$radMp3.Text = 'MP3'
$radMp3.Location = New-Object System.Drawing.Point(14, 26)
$radMp3.AutoSize = $true
$radMp3.Checked = $true
$grpConvert.Controls.Add($radMp3)

$radM4a = New-Object System.Windows.Forms.RadioButton
$radM4a.Text = 'M4A'
$radM4a.Location = New-Object System.Drawing.Point(74, 26)
$radM4a.AutoSize = $true
$grpConvert.Controls.Add($radM4a)

$chkConvRecurse = New-Object System.Windows.Forms.CheckBox
$chkConvRecurse.Text = 'Include subfolders'
$chkConvRecurse.Location = New-Object System.Drawing.Point(140, 26)
$chkConvRecurse.AutoSize = $true
$grpConvert.Controls.Add($chkConvRecurse)

$btnConvert = New-Object System.Windows.Forms.Button
$btnConvert.Text = 'Convert'
$btnConvert.Location = New-Object System.Drawing.Point(600, 20)
$btnConvert.Size = New-Object System.Drawing.Size(104, 30)
$grpConvert.Controls.Add($btnConvert)

# --- strip group
$grpStrip = New-Object System.Windows.Forms.GroupBox
$grpStrip.Text = '2. Strip Track Numbers from audio file names (uses the folder above)'
$grpStrip.Location = New-Object System.Drawing.Point(12, 122)
$grpStrip.Size = New-Object System.Drawing.Size(720, 64)
$form.Controls.Add($grpStrip)

$chkStripRecurse = New-Object System.Windows.Forms.CheckBox
$chkStripRecurse.Text = 'Include subfolders'
$chkStripRecurse.Location = New-Object System.Drawing.Point(14, 26)
$chkStripRecurse.AutoSize = $true
$grpStrip.Controls.Add($chkStripRecurse)

$lblStripNote = New-Object System.Windows.Forms.Label
$lblStripNote.Text = 'Shows the plan in the log, then asks before renaming. Nothing is overwritten.'
$lblStripNote.Location = New-Object System.Drawing.Point(150, 27)
$lblStripNote.AutoSize = $true
$grpStrip.Controls.Add($lblStripNote)

$btnStrip = New-Object System.Windows.Forms.Button
$btnStrip.Text = 'Strip Numbers'
$btnStrip.Location = New-Object System.Drawing.Point(600, 20)
$btnStrip.Size = New-Object System.Drawing.Size(104, 30)
$grpStrip.Controls.Add($btnStrip)

# --- link check group
$grpLinks = New-Object System.Windows.Forms.GroupBox
$grpLinks.Text = '3. Library Link Check (one request per address, results saved as it goes)'
$grpLinks.Location = New-Object System.Drawing.Point(12, 196)
$grpLinks.Size = New-Object System.Drawing.Size(720, 96)
$form.Controls.Add($grpLinks)

$lblList = New-Object System.Windows.Forms.Label
$lblList.Text = 'List file:'
$lblList.Location = New-Object System.Drawing.Point(14, 28)
$lblList.AutoSize = $true
$grpLinks.Controls.Add($lblList)

$txtList = New-Object System.Windows.Forms.TextBox
$txtList.Location = New-Object System.Drawing.Point(70, 25)
$txtList.Size = New-Object System.Drawing.Size(440, 23)
$grpLinks.Controls.Add($txtList)

$btnListBrowse = New-Object System.Windows.Forms.Button
$btnListBrowse.Text = 'Browse...'
$btnListBrowse.Location = New-Object System.Drawing.Point(518, 23)
$btnListBrowse.Size = New-Object System.Drawing.Size(84, 27)
$grpLinks.Controls.Add($btnListBrowse)

$lblSkip = New-Object System.Windows.Forms.Label
$lblSkip.Text = 'Skip:'
$lblSkip.Location = New-Object System.Drawing.Point(14, 62)
$lblSkip.AutoSize = $true
$grpLinks.Controls.Add($lblSkip)

$numSkip = New-Object System.Windows.Forms.NumericUpDown
$numSkip.Location = New-Object System.Drawing.Point(52, 59)
$numSkip.Size = New-Object System.Drawing.Size(70, 23)
$numSkip.Maximum = 100000
$grpLinks.Controls.Add($numSkip)

$lblMax = New-Object System.Windows.Forms.Label
$lblMax.Text = 'Max (0 = all):'
$lblMax.Location = New-Object System.Drawing.Point(140, 62)
$lblMax.AutoSize = $true
$grpLinks.Controls.Add($lblMax)

$numMax = New-Object System.Windows.Forms.NumericUpDown
$numMax.Location = New-Object System.Drawing.Point(224, 59)
$numMax.Size = New-Object System.Drawing.Size(70, 23)
$numMax.Maximum = 100000
$grpLinks.Controls.Add($numMax)

$btnLinks = New-Object System.Windows.Forms.Button
$btnLinks.Text = 'Check Links'
$btnLinks.Location = New-Object System.Drawing.Point(600, 55)
$btnLinks.Size = New-Object System.Drawing.Size(104, 30)
$grpLinks.Controls.Add($btnLinks)

# --- playlist group
$grpXspf = New-Object System.Windows.Forms.GroupBox
$grpXspf.Text = '4. Build XSPF Playlist from the folder above (blank name = the folder name)'
$grpXspf.Location = New-Object System.Drawing.Point(12, 302)
$grpXspf.Size = New-Object System.Drawing.Size(720, 64)
$form.Controls.Add($grpXspf)

$lblXspfName = New-Object System.Windows.Forms.Label
$lblXspfName.Text = 'Playlist name:'
$lblXspfName.Location = New-Object System.Drawing.Point(14, 28)
$lblXspfName.AutoSize = $true
$grpXspf.Controls.Add($lblXspfName)

$txtXspfName = New-Object System.Windows.Forms.TextBox
$txtXspfName.Location = New-Object System.Drawing.Point(104, 25)
$txtXspfName.Size = New-Object System.Drawing.Size(240, 23)
$grpXspf.Controls.Add($txtXspfName)

$chkXspfRecurse = New-Object System.Windows.Forms.CheckBox
$chkXspfRecurse.Text = 'Include subfolders'
$chkXspfRecurse.Location = New-Object System.Drawing.Point(360, 26)
$chkXspfRecurse.AutoSize = $true
$grpXspf.Controls.Add($chkXspfRecurse)

$btnXspf = New-Object System.Windows.Forms.Button
$btnXspf.Text = 'Build Playlist'
$btnXspf.Location = New-Object System.Drawing.Point(600, 20)
$btnXspf.Size = New-Object System.Drawing.Size(104, 30)
$grpXspf.Controls.Add($btnXspf)

# --- speaker group
$grpSpk = New-Object System.Windows.Forms.GroupBox
$grpSpk.Text = '5. Speaker Switcher - set the Windows sound output (pair Bluetooth in Windows first)'
$grpSpk.Location = New-Object System.Drawing.Point(12, 376)
$grpSpk.Size = New-Object System.Drawing.Size(720, 118)
$form.Controls.Add($grpSpk)

$lstDevices = New-Object System.Windows.Forms.ListBox
$lstDevices.Location = New-Object System.Drawing.Point(14, 24)
$lstDevices.Size = New-Object System.Drawing.Size(480, 82)
$grpSpk.Controls.Add($lstDevices)

$btnRefreshSpk = New-Object System.Windows.Forms.Button
$btnRefreshSpk.Text = 'Refresh List'
$btnRefreshSpk.Location = New-Object System.Drawing.Point(508, 24)
$btnRefreshSpk.Size = New-Object System.Drawing.Size(198, 30)
$grpSpk.Controls.Add($btnRefreshSpk)

$btnSetSpk = New-Object System.Windows.Forms.Button
$btnSetSpk.Text = 'Set as Output'
$btnSetSpk.Location = New-Object System.Drawing.Point(508, 62)
$btnSetSpk.Size = New-Object System.Drawing.Size(198, 30)
$grpSpk.Controls.Add($btnSetSpk)

# --- log
$lblLog = New-Object System.Windows.Forms.Label
$lblLog.Text = 'Log:'
$lblLog.Location = New-Object System.Drawing.Point(12, 506)
$lblLog.AutoSize = $true
$form.Controls.Add($lblLog)

$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Location = New-Object System.Drawing.Point(12, 528)
$txtLog.Size = New-Object System.Drawing.Size(720, 190)
$txtLog.Multiline = $true
$txtLog.ReadOnly = $true
$txtLog.ScrollBars = 'Vertical'
$txtLog.Font = New-Object System.Drawing.Font('Consolas', 9)
$txtLog.Anchor = 'Top, Bottom, Left, Right'
$form.Controls.Add($txtLog)
$script:LogBox = $txtLog

$btnClear = New-Object System.Windows.Forms.Button
$btnClear.Text = 'Clear Log'
$btnClear.Location = New-Object System.Drawing.Point(648, 728)
$btnClear.Size = New-Object System.Drawing.Size(84, 27)
$btnClear.Anchor = 'Bottom, Right'
$form.Controls.Add($btnClear)

# ---------------------------------------------------------------- wiring
$btnBrowse.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    if ($dlg.ShowDialog() -eq 'OK') { $txtFolder.Text = $dlg.SelectedPath }
})
$btnListBrowse.Add_Click({
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Filter = 'Text files (*.txt)|*.txt|All files (*.*)|*.*'
    if ($dlg.ShowDialog() -eq 'OK') { $txtList.Text = $dlg.FileName }
})
$btnConvert.Add_Click({
    $fmt = 'mp3'; if ($radM4a.Checked) { $fmt = 'm4a' }
    Log "--- Convert OGG to $($fmt.ToUpper()) in $($txtFolder.Text) ---"
    Convert-OggFiles $txtFolder.Text $fmt $chkConvRecurse.Checked
})
$btnStrip.Add_Click({
    Log "--- Strip track numbers in $($txtFolder.Text) ---"
    Strip-TrackNumbers $txtFolder.Text $chkStripRecurse.Checked
})
$btnLinks.Add_Click({
    Log "--- Link check on $($txtList.Text) ---"
    Check-Links $txtList.Text ([int]$numSkip.Value) ([int]$numMax.Value)
})
$btnXspf.Add_Click({
    Log "--- Build XSPF playlist in $($txtFolder.Text) ---"
    Build-XspfPlaylist $txtFolder.Text $txtXspfName.Text $chkXspfRecurse.Checked
})
$refreshDevices = {
    $script:PlaybackDevices = Get-PlaybackDevices
    $lstDevices.Items.Clear()
    foreach ($d in $script:PlaybackDevices) { [void]$lstDevices.Items.Add($d.Name) }
    Log "Playback devices found: $($script:PlaybackDevices.Count)"
}
$btnRefreshSpk.Add_Click($refreshDevices)
$btnSetSpk.Add_Click({
    $idx = $lstDevices.SelectedIndex
    if ($idx -lt 0) { Log "Pick a device in the list first."; return }
    $dev = $script:PlaybackDevices[$idx]
    try {
        Set-DefaultPlaybackDevice $dev.Id
        Log "Sound output set to: $($dev.Name)"
    } catch {
        Log "Could not set the output: $($_.Exception.Message)"
    }
})
$btnClear.Add_Click({ $txtLog.Clear() })

Log "File Toolbox ready. Pick a folder, then run a tool."
& $refreshDevices
[void]$form.ShowDialog()
