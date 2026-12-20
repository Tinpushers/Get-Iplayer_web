# Sets up the get_iplayer Web background service. Called by the installer (runs as Administrator).
param(
    [Parameter(Mandatory)][string]$AppDir,
    [string]$OutputDir = 'D:\Media Downloads',
    [int]$Port = 8190,
    [string]$GetIplayerDir = 'C:\Program Files\get_iplayer'
)
$ErrorActionPreference = 'Stop'
$taskName = 'get_iplayer Web'
$dataDir = Join-Path $env:ProgramData 'get_iplayer-web'
$logFile = Join-Path $dataDir 'install.log'
New-Item -ItemType Directory -Force -Path $dataDir | Out-Null
function Say($m) { Add-Content -LiteralPath $logFile -Value ("{0:u} {1}" -f (Get-Date), $m) }

if ($OutputDir -match '^[A-Za-z]:$') { $OutputDir += '\' }
Say "Installing: app=$AppDir output=$OutputDir port=$Port"

# --- carry over data from the earlier "iPlayer Recorder" preview, if present
$old = Join-Path $env:ProgramData 'iPlayerRecorder'
if ((Test-Path $old) -and -not (Test-Path (Join-Path $dataDir 'profile'))) {
    foreach ($item in 'profile', 'series-labels', 'jobs.json', 'state.json') {
        $src = Join-Path $old $item
        if (Test-Path $src) { Copy-Item -LiteralPath $src -Destination $dataDir -Recurse -Force }
    }
    Say 'Copied settings, series and queue from iPlayer Recorder'
}
if (Get-ScheduledTask -TaskName 'iPlayer Recorder' -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName 'iPlayer Recorder' -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName 'iPlayer Recorder' -Confirm:$false
    Get-NetFirewallRule -DisplayName 'iPlayer Recorder' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    Say 'Removed old iPlayer Recorder task'
}

# --- stop a running copy (upgrade)
if (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
}

# --- config (keeps any extra settings from a previous install)
$cfgPath = Join-Path $dataDir 'config.json'
$cfg = [ordered]@{ maxDownloads = 2; pvrEveryHours = 4; quality = 'fhd,hd,sd'; jellyfinUrl = 'http://localhost:8096' }
if (Test-Path $cfgPath) {
    try { (Get-Content -Raw $cfgPath | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $cfg[$_.Name] = $_.Value } } catch {}
}
$cfg.port = $Port; $cfg.outputDir = $OutputDir; $cfg.dataDir = $dataDir; $cfg.getIplayerDir = $GetIplayerDir
$cfg | ConvertTo-Json | Set-Content -LiteralPath $cfgPath -Encoding UTF8

if (-not (Test-Path -LiteralPath $OutputDir)) { New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null }

# --- firewall: home network only
Get-NetFirewallRule -DisplayName $taskName -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -DisplayName $taskName -Direction Inbound -Protocol TCP -LocalPort $Port -RemoteAddress LocalSubnet -Action Allow -Profile Any | Out-Null

# --- background task: starts with Windows, runs as SYSTEM, restarts if it stops
$server = Join-Path $AppDir 'server.ps1'
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$server`" -ConfigPath `"$cfgPath`""
$trigger = New-ScheduledTaskTrigger -AtStartup
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal `
    -Description "Web front-end for get_iplayer (http://localhost:$Port)" -Force | Out-Null
Start-ScheduledTask -TaskName $taskName

for ($i = 0; $i -lt 20; $i++) {
    Start-Sleep -Seconds 1
    try { Invoke-RestMethod "http://localhost:$Port/api/status" -TimeoutSec 3 | Out-Null; Say 'Service is answering'; exit 0 } catch {}
}
Say 'Service did not answer within 20s (it may still be starting). See logs\server.log'
exit 0
