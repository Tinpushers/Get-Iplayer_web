# Removes the get_iplayer Web background service. Called by the uninstaller.
# Recordings are never touched. Settings, followed series and history are kept unless -Purge is given.
param([switch]$Purge)
$ErrorActionPreference = 'SilentlyContinue'
$taskName = 'get_iplayer Web'
Stop-ScheduledTask -TaskName $taskName
Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
Get-NetFirewallRule -DisplayName $taskName | Remove-NetFirewallRule
# stop any get_iplayer downloads it started
Get-CimInstance Win32_Process -Filter "Name='perl.exe'" | Where-Object { $_.CommandLine -like '*get_iplayer-web*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
if ($Purge) { Remove-Item -Recurse -Force (Join-Path $env:ProgramData 'get_iplayer-web') }
exit 0
