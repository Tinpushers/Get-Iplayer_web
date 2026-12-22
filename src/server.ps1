# get_iplayer Web - a friendly web front-end for get_iplayer (unofficial)
# Runs on Windows PowerShell 5.1 (no extra modules). Started at boot by a scheduled task.
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'config.json')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Off

# ---------------------------------------------------------------- config
$AppDir = $PSScriptRoot
$AppVersion = '1.0.0'
$cfg = Get-Content -Raw -LiteralPath $ConfigPath | ConvertFrom-Json

function CfgVal($name, $default) {
    $p = $cfg.PSObject.Properties[$name]
    if ($p -and $null -ne $p.Value -and "$($p.Value)" -ne '') { return $p.Value }
    return $default
}

$Port        = [int](CfgVal 'port' 8190)
$OutputDir   = CfgVal 'outputDir' 'D:\Media Downloads'
$DataDir     = CfgVal 'dataDir' (Join-Path $env:ProgramData 'get_iplayer-web')
$GipDir      = CfgVal 'getIplayerDir' 'C:\Program Files\get_iplayer'
$MaxParallel = [int](CfgVal 'maxDownloads' 2)
$PvrHours    = [double](CfgVal 'pvrEveryHours' 4)
$Quality     = CfgVal 'quality' 'fhd,hd,sd'

$ProfileDir = Join-Path $DataDir 'profile'
$LogDir     = Join-Path $DataDir 'logs'
$JobsFile   = Join-Path $DataDir 'jobs.json'
$StateFile  = Join-Path $DataDir 'state.json'
$LabelDir   = Join-Path $DataDir 'series-labels'
foreach ($d in @($DataDir, $ProfileDir, $LogDir, $LabelDir)) { if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d | Out-Null } }

# Work out how to run get_iplayer. Calling perl directly avoids cmd.exe mangling < > in arguments.
$PerlExe = CfgVal 'perlExe' "$GipDir\perl\bin\perl.exe"
$GipScript = CfgVal 'getIplayerScript' "$GipDir\get_iplayer.pl"
$utilsBin = "$GipDir\utils\bin"
$perlBin = Split-Path $PerlExe -Parent
$sep = [IO.Path]::PathSeparator
$env:PATH = "$perlBin$sep$utilsBin$sep$env:PATH"
$env:PERL5LIB = ''

try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}
$BaseArgs = @("--profile-dir=$ProfileDir", '--nocopyright', '--encoding-console-out=UTF-8')

function Log($msg) {
    $line = "{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date), $msg
    Write-Host $line
    try { Add-Content -LiteralPath (Join-Path $LogDir 'server.log') -Value $line -Encoding UTF8 } catch {}
}

# ---------------------------------------------------------------- process helpers
function Quote-Arg([string]$a) {
    # Windows CRT quoting rules (what perl.exe uses to split its command line)
    if ($a -ne '' -and $a -notmatch '[\s"]') { return $a }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $bs = 0
    foreach ($ch in $a.ToCharArray()) {
        if ($ch -eq '\') { $bs++; continue }
        if ($ch -eq '"') { [void]$sb.Append('\' * ($bs * 2 + 1)); [void]$sb.Append('"'); $bs = 0; continue }
        if ($bs) { [void]$sb.Append('\' * $bs); $bs = 0 }
        [void]$sb.Append($ch)
    }
    if ($bs) { [void]$sb.Append('\' * ($bs * 2)) }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Get-ArgLine([string[]]$gipArgs) {
    $all = @($GipScript) + $BaseArgs + $gipArgs
    return (($all | ForEach-Object { Quote-Arg $_ }) -join ' ')
}

function Invoke-Gip([string[]]$gipArgs, [int]$timeoutSec = 120) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $PerlExe
    $psi.Arguments = Get-ArgLine $gipArgs
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
    $p = [Diagnostics.Process]::Start($psi)
    $errTask = $p.StandardError.ReadToEndAsync()
    $out = $p.StandardOutput.ReadToEnd()
    if (-not $p.WaitForExit($timeoutSec * 1000)) { try { $p.Kill() } catch {} }
    $err = $errTask.Result
    return [pscustomobject]@{ Code = $p.ExitCode; Out = $out; Err = $err }
}

function Start-Gip([string[]]$gipArgs, [string]$logBase) {
    $outLog = "$logBase.out.log"; $errLog = "$logBase.err.log"
    $sp = @{ FilePath = $PerlExe; ArgumentList = (Get-ArgLine $gipArgs); RedirectStandardOutput = $outLog; RedirectStandardError = $errLog; PassThru = $true }
    if ($env:OS -eq 'Windows_NT') { $sp.WindowStyle = 'Hidden' }
    $p = Start-Process @sp
    $null = $p.Handle   # keeps ExitCode available after exit (PowerShell 5.1 quirk)
    return $p
}

function Stop-Tree([int]$procId) {
    if ($env:OS -eq 'Windows_NT') { & taskkill.exe /T /F /PID $procId 2>&1 | Out-Null }
    else { try { Stop-Process -Id $procId -Force } catch {} }
}

function Read-Shared([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return '' }
    try {
        $fs = New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)
        $t = $sr.ReadToEnd(); $sr.Close(); return $t
    } catch { return '' }
}

# ---------------------------------------------------------------- state
$script:Jobs = New-Object System.Collections.ArrayList
$script:Procs = @{}
$script:State = [ordered]@{ lastPvr = $null; nextPvr = $null; lastRefresh = $null; jellyfinUrl = ''; jellyfinKey = ''; jellyfinPending = $false }

function Save-Jobs {
    $fin = @($script:Jobs | Where-Object { $_.status -notin @('running', 'queued') } | Select-Object -Last 60)
    $keep = @($script:Jobs | Where-Object { $_.status -in @('running', 'queued') -or $fin -contains $_ })
    $script:Jobs = New-Object System.Collections.ArrayList
    foreach ($j in $keep) { [void]$script:Jobs.Add($j) }
    ConvertTo-Json -InputObject @($keep) -Depth 5 | Set-Content -LiteralPath $JobsFile -Encoding UTF8
}
function Save-State { ConvertTo-Json -InputObject $script:State -Depth 5 | Set-Content -LiteralPath $StateFile -Encoding UTF8 }

if (Test-Path $JobsFile) {
    try {
        foreach ($j in @(Get-Content -Raw $JobsFile | ConvertFrom-Json)) {
            if ($null -eq $j) { continue }
            $h = [ordered]@{}
            foreach ($prop in $j.PSObject.Properties) { $h[$prop.Name] = $prop.Value }
            # anything cut off by a restart goes back in the queue and resumes by itself
            $wasCut = ($h.status -eq 'failed' -and "$($h.message)" -like 'Interrupted*')
            if ($h.status -in @('running', 'queued') -or $wasCut) {
                if ($h.kind -in @('pvr', 'refresh')) { $h.status = 'failed'; $h.message = 'Interrupted (server restarted)' }
                else { $h.status = 'queued'; $h.message = ''; $h.percent = 0; $h.detail = ''; $h.finished = $null }
            }
            [void]$script:Jobs.Add([pscustomobject]$h)
        }
    } catch { Log "Could not read jobs file: $_" }
}
if (Test-Path $StateFile) {
    try {
        $s = Get-Content -Raw $StateFile | ConvertFrom-Json
        foreach ($prop in $s.PSObject.Properties) { $script:State[$prop.Name] = $prop.Value }
    } catch {}
}
if ($script:State.Contains('outputDir') -and $script:State.outputDir) { $script:OutputDir = $script:State.outputDir }
if (CfgVal 'jellyfinUrl' '') { if (-not $script:State.jellyfinUrl) { $script:State.jellyfinUrl = CfgVal 'jellyfinUrl' '' } }

# ---------------------------------------------------------------- get_iplayer preferences (one-off, idempotent)
$QualityPresets = [ordered]@{
    best = 'fhd,hd,sd,web,mobile'    # 1080p50 where iPlayer has it, else 720p50, ...
    hd   = 'hd,sd,web,mobile'        # 720p
    sd   = 'sd,web,mobile'           # 540p
}
function Get-QualityList {
    $q = "$($script:State['quality'])"
    if ($QualityPresets.Contains($q)) { return $QualityPresets[$q] }
    return $QualityPresets['best']
}
function Set-GipPrefs {
    if (-not (Test-Path -LiteralPath $OutputDir)) { New-Item -ItemType Directory -Path $OutputDir | Out-Null }
    # smaller files = get_iplayer's --tv-lower-bitrate (25fps / lower-bitrate 50fps streams); otherwise make sure it's not set
    if ($script:State['smallerFiles']) { [void](Invoke-Gip @('--prefs-add', '--tv-lower-bitrate') 30) }
    else { [void](Invoke-Gip @('--prefs-del', '--tv-lower-bitrate') 30) }
    $r = Invoke-Gip @('--prefs-add', "--output-tv=$OutputDir", "--tv-quality=$(Get-QualityList)", '--subtitles', '--subdir',
        '--subdir-format=<nameshort>', '--file-prefix=<nameshort> - <sesort> - <episodeshort>', '--whitespace', '--log-progress', '--thumb', '--thumbnail-size=1280') 60
    Log "Preferences set: quality $(Get-QualityList)$(if ($script:State['smallerFiles']) { ', smaller files' }) (exit $($r.Code))"
}

# ---------------------------------------------------------------- jobs
function New-Job($kind, $title, $gipArgs, $extra) {
    $id = [guid]::NewGuid().ToString('N').Substring(0, 10)
    $job = [pscustomobject][ordered]@{
        id = $id; kind = $kind; title = $title; args = @($gipArgs); status = 'queued'; percent = 0
        detail = ''; message = ''; created = (Get-Date).ToString('o'); started = $null; finished = $null; pid = $null
        thumb = $extra.thumb; progPid = $extra.progPid; res = $null
    }
    [void]$script:Jobs.Add($job)
    Save-Jobs
    return $job
}

function Start-JobProc($job) {
    $logBase = Join-Path $LogDir $job.id
    $p = Start-Gip $job.args $logBase
    $script:Procs[$job.id] = $p
    $job.status = 'running'; $job.pid = $p.Id
    if ($job.PSObject.Properties['started']) { $job.started = (Get-Date).ToString('o') } else { $job | Add-Member -NotePropertyName started -NotePropertyValue (Get-Date).ToString('o') }
    Log "Started $($job.kind) '$($job.title)' (pid $($p.Id))"
}

function Parse-Log($job) {
    $logBase = Join-Path $LogDir $job.id
    $text = (Read-Shared "$logBase.out.log") + "`n" + (Read-Shared "$logBase.err.log")
    $lines = $text -split "[`r`n]+" | Where-Object { $_ -ne '' }
    $pct = $null; $detail = ''
    foreach ($l in $lines) {
        if ($l -match '\((hls|dash)(fhd|hd|sd|web|mobile)\d*/') {
            $r = @{ fhd = '1080p'; hd = '720p'; sd = '540p'; web = '396p'; mobile = '288p' }[$Matches[2]]
            if ($job.PSObject.Properties['res']) { $job.res = $r } else { $job | Add-Member -NotePropertyName res -NotePropertyValue $r }
        }
        if ($l -match '^\s*(\d{1,3}\.\d)%') {
            $pct = [double]$Matches[1]
            $rate = ''; $eta = ''
            if ($l -match '@\s*([\d\.]+\s*[A-Za-z]+/s)') { $rate = $Matches[1] }
            if ($l -match 'ETA: ([\d:]+)') { $eta = $Matches[1] }
            if ($rate -or $eta) { $detail = (@($rate, $(if ($eta) { "$eta left" })) | Where-Object { $_ }) -join ' - ' }
        }
        if ($l -match "INFO: Downloading tv: '(.+) \((\w+)\) \[") {
            if ($job.kind -eq 'link' -or $job.kind -eq 'series') { $job.title = $Matches[1] }
            if ($job.kind -eq 'pvr') { $job.detail = "Recording $($Matches[1])" }
            $pct = 0
        }
    }
    if ($null -ne $pct) { $job.percent = $pct }
    if ($detail -and $job.kind -ne 'pvr') { $job.detail = $detail }
    return $lines
}

function Finish-Job($job, $code, $lines) {
    $job.finished = (Get-Date).ToString('o')
    $errs = @($lines | Where-Object { $_ -match '^ERROR:' })
    $already = @($lines | Where-Object { $_ -match 'already in history' })
    $got = @($lines | Where-Object { $_ -match "INFO: Downloading tv: " }).Count
    $done = @($lines | Where-Object { $_ -match 'INFO: Downloaded' }).Count
    if ($job.kind -eq 'refresh') {
        $job.status = if ($code -eq 0) { 'done' } else { 'failed' }
        $job.message = if ($code -eq 0) { 'Programme list updated' } else { "Update failed: $($errs | Select-Object -Last 1)" }
        $script:State.lastRefresh = $job.finished
    } elseif ($job.kind -eq 'pvr') {
        $script:State.lastPvr = $job.finished
        $job.status = 'done'
        $job.message = if ($done -gt 0) { "Recorded $done new episode(s)" } else { 'No new episodes' }
        if ($errs.Count) { $job.message += " - $($errs.Count) error(s)" }
        if ($done -gt 0) { $script:State.jellyfinPending = $true }
    } elseif ($already.Count -and $got -eq 0) {
        $job.status = 'done'; $job.percent = 100; $job.message = 'Already downloaded before'
    } elseif ($code -eq 0 -and $errs.Count -eq 0) {
        $job.status = 'done'; $job.percent = 100; $job.message = 'Saved'; $script:State.jellyfinPending = $true
        if ($job.PSObject.Properties['res'] -and $job.res) { $job.message = "Saved · $($job.res)" }
    } else {
        $job.status = 'failed'
        $job.message = if ($errs.Count) { ($errs | Select-Object -Last 1) -replace '^ERROR:\s*', '' } else { "get_iplayer exited with code $code" }
    }
    $job.detail = ''
    Log "Finished $($job.kind) '$($job.title)': $($job.status) $($job.message)"
}

function Update-Jobs {
    $changed = $false
    foreach ($job in @($script:Jobs | Where-Object { $_.status -eq 'running' })) {
        $p = $script:Procs[$job.id]
        $lines = Parse-Log $job
        if ($null -eq $p) { $job.status = 'failed'; $job.message = 'Lost track of process'; $changed = $true; continue }
        if ($p.HasExited) {
            $p.WaitForExit()
            Finish-Job $job $p.ExitCode (Parse-Log $job)
            $script:Procs.Remove($job.id)
            if ($job.kind -ne 'refresh' -and $job.status -eq 'done') { try { [void](Repair-EpisodeNames) } catch { Log "Organising failed: $_" } }
            $changed = $true
        }
    }
    # start queued work
    $running = @($script:Jobs | Where-Object { $_.status -eq 'running' })
    $busyCache = @($running | Where-Object { $_.kind -in @('refresh', 'pvr') }).Count -gt 0
    foreach ($job in @($script:Jobs | Where-Object { $_.status -eq 'queued' })) {
        $running = @($script:Jobs | Where-Object { $_.status -eq 'running' })
        if ($job.kind -in @('refresh', 'pvr')) {
            if ($busyCache) { continue }
            Start-JobProc $job; $busyCache = $true; $changed = $true
        } else {
            $dl = @($running | Where-Object { $_.kind -notin @('refresh', 'pvr') }).Count
            if ($dl -lt $MaxParallel) { Start-JobProc $job; $changed = $true }
        }
    }
    if ($changed) { Save-Jobs; Save-State }
}

function Queue-Pvr {
    if (@($script:Jobs | Where-Object { $_.kind -eq 'pvr' -and $_.status -in @('queued', 'running') }).Count) { return $null }
    $script:State.nextPvr = (Get-Date).AddHours($PvrHours).ToString('o'); Save-State
    return New-Job 'pvr' 'Checking series for new episodes' @('--pvr') @{}
}
function Queue-Refresh {
    if (@($script:Jobs | Where-Object { $_.kind -eq 'refresh' -and $_.status -in @('queued', 'running') }).Count) { return $null }
    return New-Job 'refresh' 'Updating programme list' @('--refresh', '--type=tv') @{}
}

function Invoke-Jellyfin {
    if (-not $script:State.jellyfinPending) { return }
    if (@($script:Jobs | Where-Object { $_.status -in @('running', 'queued') -and $_.kind -ne 'refresh' }).Count) { return }
    $script:State.jellyfinPending = $false; Save-State
    if (-not $script:State.jellyfinUrl -or -not $script:State.jellyfinKey) { return }
    try {
        Invoke-RestMethod -Method Post -Uri ($script:State.jellyfinUrl.TrimEnd('/') + '/Library/Refresh') `
            -Headers @{ 'X-Emby-Token' = $script:State.jellyfinKey } -TimeoutSec 10 | Out-Null
        Log 'Asked Jellyfin to rescan'
    } catch { Log "Jellyfin rescan failed: $_" }
}

function Tick {
    Update-Jobs
    $now = Get-Date
    $next = $null
    if ($script:State.nextPvr) { try { $next = [datetime]::Parse($script:State.nextPvr) } catch {} }
    if ($null -eq $next -or $now -ge $next) { [void](Queue-Pvr); Update-Jobs }
    Invoke-Jellyfin
}

# ---------------------------------------------------------------- features
$Sep = '~|~'
function Search-Programmes([string]$q) {
    $q = $q.Trim()
    if ($q.Length -lt 2) { return @() }
    $fmt = "@@GIP@@<pid>$Sep<name>$Sep<episode>$Sep<channel>$Sep<expires>$Sep<duration>$Sep<thumbnail>$Sep<seriesnum>$Sep<episodenum>$Sep<web>$Sep<desc>"
    $r = Invoke-Gip @('--type=tv', '--expiry=99999999', "--listformat=$fmt", '--', [regex]::Escape($q)) 90
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $res = New-Object System.Collections.ArrayList
    foreach ($line in ($r.Out -split "`r?`n")) {
        if (-not $line.StartsWith('@@GIP@@')) { continue }
        $f = $line.Substring(7) -split [regex]::Escape($Sep), 11
        if ($f.Count -lt 11) { continue }
        $exp = 0; [void][long]::TryParse($f[4], [ref]$exp)
        $dur = 0; [void][int]::TryParse($f[5], [ref]$dur)
        $days = $null; if ($exp -gt 0) { $days = [math]::Floor(($exp - $now) / 86400) }
        $sn = 0; [void][int]::TryParse($f[7], [ref]$sn)
        $en = 0; [void][int]::TryParse($f[8], [ref]$en)
        [void]$res.Add([pscustomobject]@{
            pid = $f[0]; name = $f[1]; episode = $f[2]; channel = $f[3]; daysLeft = $days
            minutes = [math]::Round($dur / 60); thumb = $f[6]; series = $sn; ep = $en; web = $f[9]; desc = $f[10]
        })
    }
    return @($res | Select-Object -First 300)
}

# ---- whole-catalogue search (iPlayer website), for box sets and older series that
# ---- are not in get_iplayer's recent-broadcast index
function Get-JsonObjects($node, $acc, [int]$depth = 0) {
    if ($null -eq $node -or $depth -gt 40) { return }
    if ($node -is [System.Collections.IEnumerable] -and $node -isnot [string]) { foreach ($n in $node) { Get-JsonObjects $n $acc ($depth + 1) }; return }
    if ($node -is [pscustomobject]) {
        $props = $node.PSObject.Properties
        $id = $props['id']; $title = $props['title']
        if ($id -and $title -and "$($id.Value)" -match '^[a-z][0-9a-z]{7,15}$' -and $title.Value -is [string]) {
            $syn = ''; $img = ''
            $sp = $props['synopses']; if ($sp -and $sp.Value) { foreach ($k in 'small', 'medium', 'editorial') { if ($sp.Value.PSObject.Properties[$k]) { $syn = $sp.Value.$k; break } } }
            $ip = $props['images']; if ($ip -and $ip.Value) { foreach ($k in 'standard', 'promotional', 'portrait') { if ($ip.Value.PSObject.Properties[$k] -and $ip.Value.$k -is [string]) { $img = $ip.Value.$k; break } } }
            $sub = ''; $stp = $props['subtitle']; if ($stp -and $stp.Value -is [string]) { $sub = $stp.Value }
            if (-not $acc.ContainsKey($id.Value)) { $acc[$id.Value] = [pscustomobject]@{ title = $title.Value; synopsis = $syn; image = $img; subtitle = $sub } }
        }
        foreach ($pr in $props) { if ($pr.Value -isnot [string] -and $null -ne $pr.Value -and $pr.Value -isnot [ValueType]) { Get-JsonObjects $pr.Value $acc ($depth + 1) } }
    }
}

function ConvertFrom-Slug([string]$slug) {
    $t = ($slug -replace '-', ' ').Trim()
    return (Get-Culture).TextInfo.ToTitleCase($t)
}

function Read-CatalogueHtml([string]$html) {
    $info = @{}
    $m = [regex]::Match($html, '__IPLAYER_REDUX_STATE__\s*=\s*(\{.*?\})\s*;?\s*</script>', 'Singleline')
    if ($m.Success) {
        try { Get-JsonObjects ($m.Groups[1].Value | ConvertFrom-Json) $info } catch { Log "Catalogue JSON parse failed: $_" }
    }
    $progs = [ordered]@{}; $singles = [ordered]@{}
    foreach ($lm in [regex]::Matches($html, '/iplayer/(episodes|episode)/([a-z][0-9a-z]{7,15})(?:/([a-z0-9\-]+))?')) {
        $kind = $lm.Groups[1].Value; $progId = $lm.Groups[2].Value; $slug = $lm.Groups[3].Value
        $target = if ($kind -eq 'episodes') { $progs } else { $singles }
        if ($target.Contains($progId)) { continue }
        $i = $info[$progId]
        $title = if ($i) { $i.title } elseif ($slug) { ConvertFrom-Slug $slug } else { $progId }
        $target[$progId] = [pscustomobject]@{
            pid = $progId; title = $title; synopsis = $(if ($i) { $i.synopsis } else { '' }); subtitle = $(if ($i) { $i.subtitle } else { '' })
            image = $(if ($i -and $i.image) { $i.image -replace '\{recipe\}', '464x261' } else { '' })
        }
    }
    # a single episode that belongs to a programme already listed is noise
    $titles = @($progs.Values | ForEach-Object { $_.title.ToLower() })
    $one = @($singles.Values | Where-Object { $t = $_.title.ToLower(); -not @($titles | Where-Object { $t -eq $_ -or $t.StartsWith($_ + ' ') }).Count })
    return [pscustomobject]@{ programmes = @($progs.Values | Select-Object -First 24); episodes = @($one | Select-Object -First 24) }
}

function Search-Catalogue([string]$q) {
    $testFile = CfgVal 'catalogTestFile' ''
    if ($testFile) { return Read-CatalogueHtml (Get-Content -Raw -LiteralPath $testFile) }
    $url = 'https://www.bbc.co.uk/iplayer/search?q=' + [uri]::EscapeDataString($q.Trim())
    $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 20 -Headers @{ 'Accept-Language' = 'en-GB' } `
        -UserAgent 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36'
    return Read-CatalogueHtml $r.Content
}

function Get-ProgrammeEpisodes([string]$progId) {
    $r = Invoke-Gip @('--type=tv', "--pid=$progId", '--pid-recursive-list') 120
    $eps = New-Object System.Collections.ArrayList
    $inList = $false
    foreach ($line in ($r.Out -split "`r?`n")) {
        if ($line -match '^Episodes:') { $inList = $true; continue }
        if (-not $inList) { continue }
        if ($line -match '^(?<name>.*?) - (?<ep>.*), (?<ch>[^,]*), (?<pid>[a-z][0-9a-z]{7,15})\s*$') {
            [void]$eps.Add([pscustomobject]@{ pid = $Matches.pid; name = $Matches.name; episode = $Matches.ep; channel = $Matches.ch })
        }
    }
    $err = @(($r.Out + "`n" + $r.Err) -split "`r?`n" | Where-Object { $_ -match '^(ERROR|WARNING):' }) | Select-Object -First 1
    return [pscustomobject]@{ episodes = @($eps); error = $(if (-not $eps.Count -and $err) { $err } else { $null }) }
}

function Add-SeriesByPid([string]$progId, [string]$title) {
    if ($progId -notmatch '^[a-z][0-9a-z]{7,15}$') { throw 'Invalid programme id' }
    $id = Get-SafeName ("$title $progId")
    $r = Invoke-Gip @("--pvr-add=$id", '--type=tv', "--pid=$progId", '--pid-recursive') 30
    if ($r.Code -ne 0) { throw "get_iplayer could not add it: $($r.Out) $($r.Err)" }
    Set-Content -LiteralPath (Join-Path $LabelDir $id) -Value $title -Encoding UTF8
    Log "Added series by pid '$title' ($progId)"
}

function Get-SafeName([string]$s) { return (($s -replace '[^\w\-\+]+', '_').Trim('_')) }

function Get-Series {
    $dir = Join-Path $ProfileDir 'pvr'
    $list = New-Object System.Collections.ArrayList
    if (Test-Path $dir) {
        foreach ($f in Get-ChildItem -LiteralPath $dir -File) {
            $opts = @{}
            foreach ($l in (Get-Content -LiteralPath $f.FullName -Encoding UTF8)) { if ($l -match '^\s*([\w\-]+?)\s+(.*?)\s*$') { $opts[$Matches[1]] = $Matches[2] } }
            $label = Read-Shared (Join-Path $LabelDir $f.Name); $label = $label.Trim(); if (-not $label) { $label = ($opts['search0'] -replace '^\^|\$$', '' -replace '\\(.)', '$1') }
            [void]$list.Add([pscustomobject]@{ id = $f.Name; label = $label; search = $opts['search0']; disabled = [bool]$opts['disable'] })
        }
    }
    return @($list | Sort-Object label)
}

function Add-Series([string]$name) {
    $id = Get-SafeName $name
    if (-not $id) { throw 'Invalid programme name' }
    $pattern = '^' + [regex]::Escape($name) + '$'
    $r = Invoke-Gip @("--pvr-add=$id", '--type=tv', '--', $pattern) 30
    if ($r.Code -ne 0) { throw "get_iplayer could not add it: $($r.Out) $($r.Err)" }
    Set-Content -LiteralPath (Join-Path $LabelDir $id) -Value $name -Encoding UTF8
    Log "Added series '$name'"
}

function Remove-Series([string]$id) {
    if ($id -notmatch '^[\w\-\+]+$') { throw 'Invalid id' }
    $file = Join-Path (Join-Path $ProfileDir 'pvr') $id
    if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file }
    $lf = Join-Path $LabelDir $id; if (Test-Path -LiteralPath $lf) { Remove-Item -LiteralPath $lf }
    Log "Removed series '$id'"
}

# ---- tidy episode numbering. iPlayer's own numbering puts specials inside normal series
# ---- (e.g. a Christmas special as "Series 2, Episode 1", clashing with the real episode 1),
# ---- and episodes with no number at all get a broadcast-time stamp instead of SxxEyy.
# ---- We match each recording by title against TVmaze (free, no key) and rename it:
# ----   regular episode -> "Show - S02E01 - Title"
# ----   special         -> "Show\Specials\Show - S00E01 - Title"  (Series 00, the way Jellyfin/Plex/Emby expect)
# ---- Anything TVmaze can't match keeps its name, except unnumbered ones, which go to Specials with their date.
$script:TvmazeCache = @{}
function Get-NormTitle([string]$t) {
    $t = $t.ToLowerInvariant() -replace '^\s*(series|season)\s*\d+\s*[:\-]\s*', '' -replace '^\s*\d+\.\s*', ''
    $t = $t -replace "[’'`]", '' -replace '&', ' and ' -replace '[^a-z0-9]+', ' '
    $t = ($t -replace '^\s*(the|a|an)\s+', '').Trim()
    return ($t -replace '\s+', ' ')
}
# Look a programme up on TVmaze: its ids/year plus an episode map keyed by normalised title.
# Windows PowerShell 5.1 returns a JSON array from Invoke-RestMethod as ONE object (an Object[]),
# not item by item, so @(Invoke-RestMethod ...) is a one-element array holding the whole list.
# foreach over the result enumerates it the same way on 5.1 and 7.
function Get-JsonList([string]$uri, [int]$timeout = 20) {
    $raw = Invoke-RestMethod -Uri $uri -TimeoutSec $timeout
    $list = New-Object System.Collections.ArrayList
    foreach ($x in $raw) { if ($x -is [array]) { foreach ($y in $x) { [void]$list.Add($y) } } else { [void]$list.Add($x) } }
    return ,$list
}

function ConvertTo-TvInfo($sh) {
    $ck = "id:$($sh.id)"
    $c = $script:TvmazeCache[$ck]
    if ($c -and ((Get-Date) - $c.when).TotalHours -lt 24) { return $c.info }
    $eps = Get-JsonList "https://api.tvmaze.com/shows/$($sh.id)/episodes?specials=1" 20
    $map = @{}
    $sp = 0
    foreach ($e in ($eps | Sort-Object { "$($_.airdate)" }, { [int]$_.season }, { [int]("0$($_.number)") })) {
        if ($null -eq $e.number -or $e.type -like '*special*') { $sp++; $season = 0; $num = $sp } else { $season = [int]$e.season; $num = [int]$e.number }
        $n = Get-NormTitle $e.name
        if (-not $n) { continue }
        if ($map.ContainsKey($n)) { $map[$n] = $null }       # title used more than once: can't tell them apart
        else { $map[$n] = [pscustomobject]@{ season = $season; number = $num; name = $e.name } }
    }
    $year = if ("$($sh.premiered)" -match '^(\d{4})') { $Matches[1] } else { '' }
    $tvdb = $null; $imdb = $null
    if ($sh.externals) { $tvdb = $sh.externals.thetvdb; $imdb = $sh.externals.imdb }
    $info = [pscustomobject]@{ name = $sh.name; year = $year; tvdb = $tvdb; imdb = $imdb; map = $map }
    $script:TvmazeCache[$ck] = @{ when = (Get-Date); info = $info }
    return $info
}

function Get-TvmazeShow([string]$show) {
    if (-not (CfgVal 'tvmaze' $true)) { return $null }
    $key = $show.ToLowerInvariant()
    $c = $script:TvmazeCache[$key]
    if ($c -and ((Get-Date) - $c.when).TotalHours -lt 24) { return $c.info }
    $info = $null
    try {
        $sh = Invoke-RestMethod -Uri ('https://api.tvmaze.com/singlesearch/shows?q=' + [uri]::EscapeDataString($show)) -TimeoutSec 15
        $info = ConvertTo-TvInfo $sh
        Log "TVmaze: '$show' -> '$($info.name)' ($($info.year)) tvdb=$($info.tvdb) imdb=$($info.imdb), $($info.map.Count) episodes"
    } catch { Log "TVmaze lookup failed for '$show': $($_.Exception.Message)" }
    $script:TvmazeCache[$key] = @{ when = (Get-Date); info = $info }
    return $info
}

# iPlayer often lists a special as a programme of its own ("Smith and Jones: The Homemade Xmas Video"),
# while the TV listings have it as a special of the parent series ("Alas Smith and Jones").
# Try the start of the name as the series and the rest (or the episode titles) as the episode.
function Find-ParentShow([string]$name, [string[]]$titles) {
    if (-not (CfgVal 'tvmaze' $true)) { return $null }
    $key = 'parent:' + $name.ToLowerInvariant()
    $c = $script:TvmazeCache[$key]
    if ($c -and ((Get-Date) - $c.when).TotalHours -lt 24) { return $c.info }
    $found = $null
    $words = @($name -split '\s+' | Where-Object { $_ })
    $tried = 0
    for ($n = $words.Count - 1; $n -ge 1 -and -not $found -and $tried -lt 4; $n--) {
        $prefix = ($words[0..($n - 1)] -join ' ')
        $rest = ($words[$n..($words.Count - 1)] -join ' ')
        if ((Get-NormTitle $prefix).Length -lt 3) { break }
        $tried++
        try { $results = Get-JsonList ('https://api.tvmaze.com/search/shows?q=' + [uri]::EscapeDataString($prefix)) 15 } catch { continue }
        foreach ($r in ($results | Select-Object -First 4)) {
            try { $info = ConvertTo-TvInfo $r.show } catch { continue }
            foreach ($t in @($rest) + @($titles | Where-Object { $_ -and $_ -ne $name })) {
                $hit = Find-TvEpisode $info $t
                if ($hit) { $found = [pscustomobject]@{ info = $info; episodeTitle = $t; hit = $hit }; break }
            }
            if ($found) { break }
        }
    }
    if ($found) { Log "TVmaze: '$name' is '$($found.hit.name)' from '$($found.info.name)' ($($found.info.year)) tvdb=$($found.info.tvdb)" }
    $script:TvmazeCache[$key] = @{ when = (Get-Date); info = $found }
    return $found
}
function Get-SafeFileName([string]$s) { return (($s -replace '[\\/:*?"<>|]', '') -replace '\s+', ' ').Trim().TrimEnd('.') }
function Find-TvEpisode($tv, [string]$title) {
    if (-not $tv) { return $null }
    $n = Get-NormTitle $title
    if (-not $n -or $n -match '^(episode|part|chapter|show|programme|edition|day|week)?\s*\d+$' -or $n -match '^(episode|part)\s+\w+$') { return $null }
    return $tv.map[$n]
}

# "Jonathan Creek (1997) [tvdbid-75033]" -> base "Jonathan Creek"
function Get-ShowBase([string]$folder) { return (($folder -replace '\s*\[(tvdbid|tmdbid|imdbid)-[^\]]+\]\s*', '' -replace '\s*\(\d{4}\)\s*$', '').Trim()) }

# ---- Organise recordings the way Jellyfin/Plex/Emby expect:
# ----   Show (Year) [tvdbid-N]\Season 02\Show - S02E01 - Title.mp4
# ----   Show (Year) [tvdbid-N]\Season 00\Show - S00E01 - Special.mp4
# ---- Episode numbers come from TVmaze (matched by title), because iPlayer often numbers specials as
# ---- ordinary episodes. Files TVmaze can't match keep iPlayer's number (or go to Season 00 if they have none).
function Get-Opt([string]$name, $default) {
    if ($script:State.Contains($name) -and $null -ne $script:State[$name] -and "$($script:State[$name])" -ne '') { return [bool]$script:State[$name] }
    return $default
}
function Repair-EpisodeNames {
    if (-not (Test-Path -LiteralPath $OutputDir)) { return 0 }
    if (-not (Get-Opt 'organise' $true)) { return 0 }
    # unless the user asked us to, leave alone anything that was already in the folder before organising was set up
    $since = $null
    if (-not (Get-Opt 'organiseExisting' $false) -and $script:State['organiseSince']) { try { $since = [datetime]::Parse($script:State['organiseSince']) } catch {} }
    $changed = 0
    $mediaRx = '\.(mp4|m4a|srt|ts|mkv|jpg)$'
    $byBase = @{}
    foreach ($d in Get-ChildItem -LiteralPath $OutputDir -Directory -ErrorAction SilentlyContinue) {
        $base = Get-ShowBase $d.Name
        if (-not $byBase.ContainsKey($base.ToLowerInvariant())) { $byBase[$base.ToLowerInvariant()] = @() }
        $byBase[$base.ToLowerInvariant()] += $d
    }
    foreach ($k in $byBase.Keys) {
        $dirs = $byBase[$k]
        $base = Get-ShowBase $dirs[0].Name
        $files = @()
        foreach ($d in $dirs) { $files += @(Get-ChildItem -LiteralPath $d.FullName -File -Recurse -Depth 1 -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $mediaRx -and $_.Name -notmatch '^(folder|poster|backdrop|fanart)\.jpg$' }) }
        $keepFolder = $null
        if ($since) {
            $oldOnes = @($files | Where-Object { $_.LastWriteTime -lt $since -and $_.CreationTime -lt $since })
            if ($oldOnes.Count) {
                # this programme already has recordings the user didn't want moved: file new ones alongside them
                $keepFolder = ($oldOnes[0].Directory | ForEach-Object { if ($_.Name -match '^(Season \d+|Specials)$') { $_.Parent } else { $_ } }).FullName
                $files = @($files | Where-Object { $oldOnes -notcontains $_ })
            }
        }
        if (-not $files.Count) { continue }

        $parsed = @(foreach ($f in $files) {
            $m = [regex]::Match($f.Name, '^(?<show>.+?) - (?<tag>[sS]\d{1,3}[eE]\d{1,4}[a-z]?|\d{12}|\d{4}-\d{2}-\d{2})? ?- (?<title>.*?)(?<ext>(\.[a-z]{2,3})?\.(mp4|m4a|srt|ts|mkv|jpg))$')
            $m2 = [regex]::Match($f.Name, '^(?<show>.+?) - (?<tag>[sS]\d{1,3}[eE]\d{1,4}[a-z]?)(?<ext>(\.[a-z]{2,3})?\.(mp4|m4a|srt|ts|mkv|jpg))$')
            if ($m.Success) { $tag = $m.Groups['tag'].Value; $title = $m.Groups['title'].Value.Trim(); $ext = $m.Groups['ext'].Value }
            elseif ($m2.Success) { $tag = $m2.Groups['tag'].Value; $title = $base; $ext = $m2.Groups['ext'].Value }   # "Show - S01E01.mp4"
            else {
                # anything else, e.g. "Show.mp4" or "Show - Title.mp4"
                $em = [regex]::Match($f.Name, '(?<ext>(\.[a-z]{2,3})?\.(mp4|m4a|srt|ts|mkv|jpg))$')
                $ext = $em.Groups['ext'].Value; $title = $f.Name.Substring(0, $f.Name.Length - $ext.Length).Trim(); $tag = ''
                if ($title.StartsWith("$base - ")) { $title = $title.Substring($base.Length + 3).Trim() }
            }
            if (-not $title -or $title -eq $base) { $title = $base }
            [pscustomobject]@{ file = $f; tag = $tag; title = $title; ext = $ext; key = "$tag|$title" }
        })

        # only trust TVmaze if it's clearly the same programme: same name, or at least one episode title matches
        $tv = Get-TvmazeShow $base
        if ($tv) {
            $hits = @($parsed | Where-Object { Find-TvEpisode $tv $_.title }).Count
            if ($hits -eq 0 -and (Get-NormTitle $tv.name) -ne (Get-NormTitle $base)) { Log "TVmaze result '$($tv.name)' doesn't look like '$base'; not using it"; $tv = $null }
        }
        if (-not $tv -and @($parsed | Group-Object key).Count -eq 1) {
            # a one-off with no listing of its own: it may really be a special of another series
            $parent = Find-ParentShow $base @($parsed[0].title)
            if ($parent) {
                $tv = $parent.info
                foreach ($p in $parsed) { $p.title = $parent.episodeTitle; $p.key = "|$($p.title)" }
                $base = Get-SafeFileName $tv.name
            }
        }

        $showFolder = $base
        if ($tv) {
            if ($tv.year) { $showFolder += " ($($tv.year))" }
            if ($tv.tvdb) { $showFolder += " [tvdbid-$($tv.tvdb)]" } elseif ($tv.imdb) { $showFolder += " [imdbid-$($tv.imdb)]" }
        }
        $showDir = Join-Path $OutputDir (Get-SafeFileName $showFolder)
        if ($keepFolder) { $showDir = $keepFolder }

        # work out SxxEyy for each distinct episode (an episode can have .mp4 + .srt + .jpg)
        $episodes = @($parsed | Group-Object key)
        $plan = @{}
        $unnumbered = @()
        $usedSpecials = @($episodes | ForEach-Object { $_.Group[0].tag } | Where-Object { $_ -match '^[sS]00[eE](\d+)' } | ForEach-Object { [int]($_ -replace '^[sS]00[eE](\d+).*$', '$1') })
        foreach ($g in $episodes) {
            $p = $g.Group[0]
            $hit = Find-TvEpisode $tv $p.title
            if ($hit) { $plan[$g.Name] = @{ season = $hit.season; tag = ('S{0:00}E{1:00}' -f $hit.season, $hit.number) } }
            elseif ($p.tag -match '^[sS](\d+)[eE](\d+)(.*)$') { $plan[$g.Name] = @{ season = [int]$Matches[1]; tag = ('S{0:00}E{1:00}{2}' -f [int]$Matches[1], [int]$Matches[2], $Matches[3]) } }
            else { $unnumbered += $g }
        }
        if ($unnumbered.Count -eq 1 -and $episodes.Count -eq 1) {
            # a one-off programme: show it as a normal single episode rather than "Season Unknown"
            $plan[$unnumbered[0].Name] = @{ season = 1; tag = 'S01E01' }
        } else {
            $taken = @($usedSpecials) + @($plan.Values | Where-Object { $_.season -eq 0 } | ForEach-Object { [int]($_.tag -replace '^S00E(\d+).*$', '$1') })
            $next = 0; if ($taken.Count) { $next = ($taken | Measure-Object -Maximum).Maximum }
            foreach ($g in ($unnumbered | Sort-Object { $_.Group[0].tag })) {
                $next++
                $plan[$g.Name] = @{ season = 0; tag = ('S00E{0:00}' -f $next) }
            }
        }

        foreach ($p in $parsed) {
            $pl = $plan[$p.key]
            $dir = Join-Path $showDir ('Season {0:00}' -f $pl.season)
            $name = if ($p.title -eq $base) { "$base - $($pl.tag)" } else { "$base - $($pl.tag) - $($p.title)" }
            $dest = Join-Path $dir ((Get-SafeFileName $name) + $p.ext)
            if ($dest -eq $p.file.FullName) { continue }
            if (Test-Path -LiteralPath $dest) { continue }
            try { $fs = [IO.File]::Open($p.file.FullName, 'Open', 'ReadWrite', 'None'); $fs.Close() } catch { continue }   # still being written
            if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
            try { Move-Item -LiteralPath $p.file.FullName -Destination $dest; $changed++ } catch { Log "Could not move $($p.file.Name): $_" }
        }

        # programmes media servers can't look up online: use the iPlayer picture as poster/background
        if (-not $tv -and (Test-Path -LiteralPath $showDir) -and -not (Test-Path -LiteralPath (Join-Path $showDir 'folder.jpg'))) {
            $pic = Get-ChildItem -LiteralPath $showDir -Filter *.jpg -Recurse -Depth 1 -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '^(folder|poster|backdrop|fanart)\.jpg$' } | Sort-Object Name | Select-Object -First 1
            if ($pic) {
                try {
                    Copy-Item -LiteralPath $pic.FullName -Destination (Join-Path $showDir 'folder.jpg')
                    Copy-Item -LiteralPath $pic.FullName -Destination (Join-Path $showDir 'backdrop.jpg')
                    $changed++
                } catch {}
            }
        }

        # tidy up folders left empty (old "Specials", old un-tagged show folder). Our own poster/backdrop
        # don't count: once the recordings have moved on they'd only keep a stale programme alive in Jellyfin.
        foreach ($d in $dirs) {
            if ($d.FullName -ne $showDir -and -not (Get-ChildItem -LiteralPath $d.FullName -File -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '^(folder|backdrop)\.jpg$' })) {
                foreach ($j in 'folder.jpg', 'backdrop.jpg') { $jp = Join-Path $d.FullName $j; if (Test-Path -LiteralPath $jp) { Remove-Item -LiteralPath $jp -ErrorAction SilentlyContinue } }
            }
            foreach ($sub in @(Get-ChildItem -LiteralPath $d.FullName -Directory -ErrorAction SilentlyContinue)) {
                if (-not (Get-ChildItem -LiteralPath $sub.FullName -Force -ErrorAction SilentlyContinue)) { Remove-Item -LiteralPath $sub.FullName -ErrorAction SilentlyContinue }
            }
            if ($d.FullName -ne $showDir -and -not (Get-ChildItem -LiteralPath $d.FullName -Force -ErrorAction SilentlyContinue)) { Remove-Item -LiteralPath $d.FullName -ErrorAction SilentlyContinue }
        }
    }
    if ($changed) { Log "Organised $changed file(s) into show/season folders"; $script:State.jellyfinPending = $true }
    return $changed
}

function Get-Recent {
    if (-not (Test-Path -LiteralPath $OutputDir)) { return @() }
    $files = Get-ChildItem -LiteralPath $OutputDir -Recurse -File -Include *.mp4, *.m4a -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 40
    return @($files | ForEach-Object {
        [pscustomobject]@{ name = $_.BaseName; folder = $(if ($_.Directory.Name -match '^(Season \d+|Specials)$') { "$(Get-ShowBase $_.Directory.Parent.Name) · $($_.Directory.Name)" } else { Get-ShowBase $_.Directory.Name }); sizeMB = [math]::Round($_.Length / 1MB); when = $_.LastWriteTime.ToString('o') }
    })
}

function Test-Folder([string]$path) {
    # returns $null if usable, otherwise a reason
    if (-not $path) { return 'Please choose a folder.' }
    if (-not [IO.Path]::IsPathRooted($path)) { return 'Use a full path, e.g. D:\Media Downloads' }
    if ($path.IndexOfAny([IO.Path]::GetInvalidPathChars()) -ge 0) { return 'That path contains characters Windows does not allow.' }
    try { if (-not (Test-Path -LiteralPath $path)) { New-Item -ItemType Directory -Path $path -ErrorAction Stop | Out-Null } }
    catch { return "Could not create that folder: $($_.Exception.Message)" }
    $probe = Join-Path $path ('.write-test-' + [guid]::NewGuid().ToString('N'))
    try { [IO.File]::WriteAllText($probe, 'ok'); Remove-Item -LiteralPath $probe -Force }
    catch { return 'That folder exists but recordings cannot be saved there (no write access).' }
    return $null
}

function Get-Folders([string]$path) {
    if (-not $path) {
        $roots = @(Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Root -and (Test-Path -LiteralPath $_.Root) } |
            ForEach-Object { [pscustomobject]@{ name = $_.Root.TrimEnd('\'); path = $_.Root } })
        return [pscustomobject]@{ path = ''; parent = $null; dirs = $roots }
    }
    if (-not (Test-Path -LiteralPath $path -PathType Container)) { throw 'Folder not found' }
    $full = (Get-Item -LiteralPath $path).FullName
    $parentItem = [IO.Path]::GetDirectoryName($full.TrimEnd([char]92, [char]47))
    $dirs = @(Get-ChildItem -LiteralPath $full -Directory -ErrorAction SilentlyContinue |
        Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::Hidden) -and -not ($_.Attributes -band [IO.FileAttributes]::System) } |
        Sort-Object Name | Select-Object -First 500 | ForEach-Object { [pscustomobject]@{ name = $_.Name; path = $_.FullName } })
    if (-not $parentItem) { $parentItem = '' }
    return [pscustomobject]@{ path = $full; parent = $parentItem; dirs = $dirs }
}

function Set-OutputFolder([string]$path) {
    $path = $path.Trim().TrimEnd('\')
    if ($path -match '^[A-Za-z]:$') { $path += '\' }
    $why = Test-Folder $path
    if ($why) { throw $why }
    $script:OutputDir = $path
    $script:State.outputDir = $path
    Save-State
    Set-GipPrefs
    Log "Destination folder changed to $path"
}

function Get-CacheInfo {
    $f = Join-Path $ProfileDir 'tv.cache'
    $updating = @($script:Jobs | Where-Object { $_.kind -in @('refresh', 'pvr') -and $_.status -eq 'running' }).Count -gt 0
    if (Test-Path -LiteralPath $f) {
        $age = ((Get-Date) - (Get-Item -LiteralPath $f).LastWriteTime).TotalHours
        return [pscustomobject]@{ ready = $true; ageHours = [math]::Round($age, 1); updating = $updating }
    }
    return [pscustomobject]@{ ready = $false; ageHours = $null; updating = $updating }
}

function Get-Status {
    $jobs = @($script:Jobs | Sort-Object created -Descending | Select-Object id, kind, title, status, percent, detail, message, created, started, finished, thumb, progPid, res)
    return [pscustomobject]@{
        cache = Get-CacheInfo; jobs = $jobs; outputDir = $OutputDir
        lastPvr = $script:State.lastPvr; nextPvr = $script:State.nextPvr
        jellyfin = [pscustomobject]@{ url = $script:State.jellyfinUrl; hasKey = [bool]$script:State.jellyfinKey }
        passwordSet = (Test-PasswordOn); version = $AppVersion
        organise = (Get-Opt 'organise' $true); organiseExisting = (Get-Opt 'organiseExisting' $false)
        quality = $(if ($script:State['quality']) { "$($script:State['quality'])" } else { 'best' }); smallerFiles = [bool]$script:State['smallerFiles']
    }
}

# ---------------------------------------------------------------- optional password
function Get-Sha256([string]$text) {
    $sha = [Security.Cryptography.SHA256]::Create()
    $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text))
    return -join ($bytes | ForEach-Object { $_.ToString('x2') })
}
function New-Token {
    $b = New-Object byte[] 24
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
    return -join ($b | ForEach-Object { $_.ToString('x2') })
}
function Test-PasswordOn { return [bool]$script:State['passwordHash'] }
function Get-Sessions { return @($script:State['sessions'] | Where-Object { $_ }) }
function Test-Session($req) {
    $c = $req.Cookies['giw_session']
    if (-not $c -or -not $c.Value) { return $false }
    $h = Get-Sha256 $c.Value
    return (Get-Sessions) -contains $h
}
function New-Session($ctx) {
    $t = New-Token
    $script:State['sessions'] = @(@(Get-Sessions | Select-Object -Last 19) + (Get-Sha256 $t))
    Save-State
    $ctx.Response.AddHeader('Set-Cookie', "giw_session=$t; Path=/; HttpOnly; SameSite=Strict; Max-Age=31536000")
}
function Set-AppPassword([string]$pw) {
    if ($pw.Length -lt 4) { throw 'Use a password of at least 4 characters.' }
    $salt = New-Token
    $script:State['passwordSalt'] = $salt
    $script:State['passwordHash'] = Get-Sha256 ($salt + $pw)
    $script:State['sessions'] = @()
    Save-State
}
function Test-AppPassword([string]$pw) {
    return (Get-Sha256 ($script:State['passwordSalt'] + $pw)) -eq $script:State['passwordHash']
}

# ---------------------------------------------------------------- http
function Send($ctx, [int]$code, [string]$body, [string]$type = 'application/json; charset=utf-8') {
    $bytes = [Text.Encoding]::UTF8.GetBytes($body)
    $ctx.Response.StatusCode = $code
    $ctx.Response.ContentType = $type
    $ctx.Response.AddHeader('Cache-Control', 'no-store')
    $ctx.Response.ContentLength64 = $bytes.Length
    $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $ctx.Response.OutputStream.Close()
}
function SendJson($ctx, $obj, [int]$code = 200) { Send $ctx $code (ConvertTo-Json -InputObject $obj -Depth 6 -Compress) }
function Read-Body($ctx) {
    $sr = New-Object IO.StreamReader($ctx.Request.InputStream, [Text.Encoding]::UTF8)
    $t = $sr.ReadToEnd(); $sr.Close()
    if ($t) { return $t | ConvertFrom-Json } else { return [pscustomobject]@{} }
}

function Handle($ctx) {
    $req = $ctx.Request
    $path = $req.Url.AbsolutePath
    $method = $req.HttpMethod
    if ($method -eq 'POST') {
        # basic CSRF guard: only accept JSON posts from our own page
        if ($req.ContentType -notlike 'application/json*') { SendJson $ctx @{ error = 'Bad request' } 400; return }
    }
    if ((Test-PasswordOn) -and -not (Test-Session $req)) {
        if ($path -eq '/api/login' -and $method -eq 'POST') {
            $b = Read-Body $ctx
            if (Test-AppPassword "$($b.password)") { New-Session $ctx; SendJson $ctx @{ ok = $true } }
            else { Start-Sleep -Seconds 1; SendJson $ctx @{ error = 'Wrong password' } 401 }
            return
        }
        if ($path -eq '/') { Send $ctx 200 (Get-Content -Raw -Encoding UTF8 (Join-Path $AppDir 'www\login.html')) 'text/html; charset=utf-8'; return }
        SendJson $ctx @{ error = 'Please sign in'; login = $true } 401; return
    }
    switch -regex ($path) {
        '^/$' { Send $ctx 200 (Get-Content -Raw -Encoding UTF8 (Join-Path $AppDir 'www\index.html')) 'text/html; charset=utf-8'; return }
        '^/api/status$' { SendJson $ctx (Get-Status); return }
        '^/api/logout$' {
            $c = $req.Cookies['giw_session']
            if ($c) { $h = Get-Sha256 $c.Value; $script:State['sessions'] = @(Get-Sessions | Where-Object { $_ -ne $h }); Save-State }
            $ctx.Response.AddHeader('Set-Cookie', 'giw_session=; Path=/; Max-Age=0')
            SendJson $ctx @{ ok = $true }; return
        }
        '^/api/search$' {
            $q = $req.QueryString['q']
            $cache = Get-CacheInfo
            if (-not $cache.ready) { [void](Queue-Refresh); Update-Jobs; SendJson $ctx @{ results = @(); building = $true }; return }
            SendJson $ctx @{ results = @(Search-Programmes $q); building = $false }; return
        }
        '^/api/catalog$' {
            try { SendJson $ctx (Search-Catalogue $req.QueryString['q']) }
            catch { Log "Catalogue search failed: $_"; SendJson $ctx @{ programmes = @(); episodes = @(); error = 'Could not reach the iPlayer website' } }
            return
        }
        '^/api/programme$' {
            $p = "$($req.QueryString['pid'])"
            if ($p -notmatch '^[a-z][0-9a-z]{7,15}$') { SendJson $ctx @{ error = 'Bad id' } 400; return }
            SendJson $ctx (Get-ProgrammeEpisodes $p); return
        }
        '^/api/download$' {
            $b = Read-Body $ctx
            if ($b.pid -and $b.pid -match '^[a-z][0-9a-z]{7,15}$') {
                $j = New-Job 'episode' "$($b.title)" @('--type=tv', "--pid=$($b.pid)") @{ thumb = $b.thumb; progPid = $b.pid }
            } elseif ($b.brandPid -and $b.brandPid -match '^[a-z][0-9a-z]{7,15}$') {
                $j = New-Job 'series' "$($b.title) (all episodes)" @('--type=tv', "--pid=$($b.brandPid)", '--pid-recursive') @{ thumb = $b.thumb }
            } elseif ($b.url -and $b.url -match '^https://www\.bbc\.co\.uk/iplayer/(episode|episodes|programmes)/[A-Za-z0-9]+') {
                $a = @('--type=tv', "--pid=$($b.url.Trim())")
                $kind = 'link'
                if ($b.url -match '/iplayer/episodes/') { $a += '--pid-recursive'; $kind = 'series' }
                $j = New-Job $kind $b.url.Trim() $a @{}
            } else { SendJson $ctx @{ error = 'That does not look like an iPlayer episode or programme link.' } 400; return }
            Update-Jobs
            SendJson $ctx @{ ok = $true; id = $j.id }; return
        }
        '^/api/download-many$' {
            $b = Read-Body $ctx
            $n = 0; $skipped = 0
            $busy = @{}; foreach ($j in $script:Jobs) { if ($j.progPid -and $j.status -ne 'failed') { $busy[$j.progPid] = 1 } }
            foreach ($it in @($b.items)) {
                if (-not $it -or "$($it.pid)" -notmatch '^[a-z][0-9a-z]{7,15}$') { continue }
                if ($busy[$it.pid]) { $skipped++; continue }
                [void](New-Job 'episode' "$($it.title)" @('--type=tv', "--pid=$($it.pid)") @{ thumb = $it.thumb; progPid = $it.pid })
                $busy[$it.pid] = 1; $n++
            }
            Update-Jobs
            SendJson $ctx @{ ok = $true; queued = $n; skipped = $skipped }; return
        }
        '^/api/cancel$' {
            $b = Read-Body $ctx
            $job = $script:Jobs | Where-Object { $_.id -eq $b.id } | Select-Object -First 1
            if ($job) {
                if ($job.status -eq 'running' -and $script:Procs[$job.id]) { Stop-Tree $script:Procs[$job.id].Id; $script:Procs.Remove($job.id) }
                if ($job.status -eq 'queued') { $script:Jobs.Remove($job) }
                elseif ($job.status -eq 'running') { $job.status = 'failed'; $job.message = 'Cancelled'; $job.finished = (Get-Date).ToString('o') }
                Save-Jobs
            }
            SendJson $ctx @{ ok = $true }; return
        }
        '^/api/retry$' {
            $b = Read-Body $ctx
            $job = $script:Jobs | Where-Object { $_.id -eq $b.id } | Select-Object -First 1
            if ($job -and $job.status -eq 'failed') { $job.status = 'queued'; $job.message = ''; $job.percent = 0; $job.finished = $null; $job.created = (Get-Date).ToString('o'); Save-Jobs; Update-Jobs }
            SendJson $ctx @{ ok = $true }; return
        }
        '^/api/retry-failed$' {
            $n = 0
            foreach ($job in @($script:Jobs | Where-Object { $_.status -eq 'failed' -and $_.kind -notin @('pvr', 'refresh') })) {
                $job.status = 'queued'; $job.message = ''; $job.percent = 0; $job.finished = $null; $job.created = (Get-Date).ToString('o'); $n++
            }
            Save-Jobs; Update-Jobs; SendJson $ctx @{ ok = $true; queued = $n }; return
        }
        '^/api/clear$' {
            $keep = @($script:Jobs | Where-Object { $_.status -in @('running', 'queued') })
            $script:Jobs = New-Object System.Collections.ArrayList; foreach ($k in $keep) { [void]$script:Jobs.Add($k) }
            Save-Jobs; SendJson $ctx @{ ok = $true }; return
        }
        '^/api/series$' {
            if ($method -eq 'POST') {
                $b = Read-Body $ctx
                try { if ($b.pid) { Add-SeriesByPid "$($b.pid)" "$($b.name)" } else { Add-Series "$($b.name)" }; [void](Queue-Pvr); Update-Jobs; SendJson $ctx @{ ok = $true } }
                catch { SendJson $ctx @{ error = "$_" } 400 }
                return
            }
            SendJson $ctx @{ series = @(Get-Series) }; return
        }
        '^/api/series/delete$' {
            $b = Read-Body $ctx
            try { Remove-Series "$($b.id)"; SendJson $ctx @{ ok = $true } } catch { SendJson $ctx @{ error = "$_" } 400 }
            return
        }
        '^/api/pvr/run$' { [void](Queue-Pvr); Update-Jobs; SendJson $ctx @{ ok = $true }; return }
        '^/api/refresh$' { [void](Queue-Refresh); Update-Jobs; SendJson $ctx @{ ok = $true }; return }
        '^/api/recent$' { SendJson $ctx @{ files = @(Get-Recent) }; return }
        '^/api/folders$' {
            try { SendJson $ctx (Get-Folders $req.QueryString['path']) } catch { SendJson $ctx @{ error = "$_" } 400 }
            return
        }
        '^/api/settings$' {
            $b = Read-Body $ctx
            if ($b.outputDir -and "$($b.outputDir)" -ne $OutputDir) {
                try { Set-OutputFolder "$($b.outputDir)" } catch { SendJson $ctx @{ error = "$_" } 400; return }
            }
            $prefsChanged = $false
            if ($b.quality -and $QualityPresets.Contains("$($b.quality)") -and "$($b.quality)" -ne "$($script:State['quality'])") { $script:State['quality'] = "$($b.quality)"; $prefsChanged = $true }
            if ($null -ne $b.smallerFiles -and [bool]$b.smallerFiles -ne [bool]$script:State['smallerFiles']) { $script:State['smallerFiles'] = [bool]$b.smallerFiles; $prefsChanged = $true }
            if ($prefsChanged) { Save-State; Set-GipPrefs }
            $runOrganise = $false
            if ($null -ne $b.organise) { $script:State['organise'] = [bool]$b.organise; $runOrganise = [bool]$b.organise }
            if ($null -ne $b.organiseExisting) {
                if ([bool]$b.organiseExisting -and -not (Get-Opt 'organiseExisting' $false)) { $runOrganise = $true }
                $script:State['organiseExisting'] = [bool]$b.organiseExisting
            }
            Save-State
            if ($runOrganise) { try { [void](Repair-EpisodeNames) } catch { Log "Organising failed: $_" } }
            if ($b.clearPassword) { $script:State['passwordHash'] = ''; $script:State['passwordSalt'] = ''; $script:State['sessions'] = @(); Save-State; Log 'Password removed' }
            elseif ($b.newPassword) {
                try { Set-AppPassword "$($b.newPassword)"; New-Session $ctx; Log 'Password set' } catch { SendJson $ctx @{ error = "$_" } 400; return }
            }
            if ($null -ne $b.jellyfinUrl) { $script:State.jellyfinUrl = "$($b.jellyfinUrl)".Trim() }
            if ($b.jellyfinKey) { $script:State.jellyfinKey = "$($b.jellyfinKey)".Trim() }
            Save-State
            $ok = $null
            if ($script:State.jellyfinUrl -and $script:State.jellyfinKey) {
                try {
                    Invoke-RestMethod -Uri ($script:State.jellyfinUrl.TrimEnd('/') + '/System/Info') -Headers @{ 'X-Emby-Token' = $script:State.jellyfinKey } -TimeoutSec 8 | Out-Null
                    $ok = $true
                } catch { $ok = $false }
            }
            SendJson $ctx @{ ok = $true; jellyfinWorks = $ok }; return
        }
        default { SendJson $ctx @{ error = 'Not found' } 404; return }
    }
}

# ---------------------------------------------------------------- main
Log "Starting get_iplayer Web on port $Port (output: $OutputDir)"
Set-GipPrefs
if (-not $script:State['organiseSince']) { $script:State['organiseSince'] = (Get-Date).ToString('o'); Save-State }
try { [void](Repair-EpisodeNames) } catch { Log "Organising failed: $_" }
if (-not (Get-CacheInfo).ready) { [void](Queue-Refresh) }
if (-not $script:State.nextPvr) { $script:State.nextPvr = (Get-Date).AddMinutes(10).ToString('o'); Save-State }

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add((CfgVal 'prefix' "http://+:$Port/"))
$listener.Start()
Log 'Listening'

while ($listener.IsListening) {
    $task = $listener.GetContextAsync()
    while (-not $task.Wait(1000)) {
        try { Tick } catch { Log "Tick error: $_" }
    }
    $ctx = $task.Result
    try { Handle $ctx }
    catch {
        Log "Request error on $($ctx.Request.Url.AbsolutePath): $_"
        try { SendJson $ctx @{ error = "$_" } 500 } catch {}
    }
    try { Update-Jobs } catch {}
}
