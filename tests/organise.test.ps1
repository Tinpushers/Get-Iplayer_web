# Runs the recording organiser against sample files and real TVmaze data.
# Used by the build on Windows PowerShell 5.1 (the version the app runs on).
param([string]$Server = (Join-Path $PSScriptRoot '..\src\server.ps1'))
$ErrorActionPreference = 'Stop'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}
function Log($m) { Write-Host "  log: $m" }
function CfgVal($n, $d) { $d }
$script:State = @{}
$OutputDir = Join-Path ([IO.Path]::GetTempPath()) ('giw-test-' + [guid]::NewGuid().ToString('N').Substring(0, 6))

$code = Get-Content -Raw -LiteralPath $Server
$a = $code.IndexOf('$script:TvmazeCache = @{}'); $b = $code.IndexOf('function Get-Recent')
. ([scriptblock]::Create($code.Substring($a, $b - $a)))

function Touch($rel) { $p = Join-Path $OutputDir $rel; New-Item -ItemType Directory -Force -Path (Split-Path $p) | Out-Null; Set-Content -LiteralPath $p -Value 'x' }
Touch 'Jonathan Creek\Jonathan Creek - s02e01 - The Black Canary.mp4'
Touch 'Jonathan Creek\Jonathan Creek - s02e01 - Danse Macabre.mp4'
Touch 'Jonathan Creek\Jonathan Creek - s02e01 - Danse Macabre.srt'
Touch 'Halt and Catch Fire\Halt and Catch Fire - s01e01 - I O.mp4'
Touch "Gardeners' World\Gardeners' World - s58e01 - Episode 1.mp4"
Touch 'Smith and Jones The Homemade Xmas Video\Season 01\Smith and Jones The Homemade Xmas Video - S01E01.mp4'
Touch 'Smith and Jones The Homemade Xmas Video\folder.jpg'
Touch 'Some Made Up One-off Zzqx\Some Made Up One-off Zzqx - 199912252000 - Some Made Up One-off Zzqx.mp4'

Write-Host "PowerShell $($PSVersionTable.PSVersion)"
Repair-EpisodeNames | Out-Null
$second = Repair-EpisodeNames

$expect = @(
    'Jonathan Creek (1997) [tvdbid-75033]\Season 00\Jonathan Creek - S00E01 - The Black Canary.mp4',
    'Jonathan Creek (1997) [tvdbid-75033]\Season 02\Jonathan Creek - S02E01 - Danse Macabre.mp4',
    'Jonathan Creek (1997) [tvdbid-75033]\Season 02\Jonathan Creek - S02E01 - Danse Macabre.srt',
    'Halt and Catch Fire (2014) [tvdbid-271910]\Season 01\Halt and Catch Fire - S01E01 - I O.mp4',
    "Gardeners' World (1968) [tvdbid-82623]\Season 58\Gardeners' World - S58E01 - Episode 1.mp4",
    'Alas Smith and Jones (1984) [tvdbid-83246]\Season 00\Alas Smith and Jones - S00E01 - The Homemade Xmas Video.mp4',
    'Some Made Up One-off Zzqx\Season 01\Some Made Up One-off Zzqx - S01E01.mp4'
)
$fail = 0
foreach ($e in $expect) { if (Test-Path -LiteralPath (Join-Path $OutputDir $e)) { Write-Host "  ok   $e" } else { Write-Host "  MISSING $e"; $fail++ } }
foreach ($gone in 'Jonathan Creek', 'Smith and Jones The Homemade Xmas Video') { if (Test-Path -LiteralPath (Join-Path $OutputDir $gone)) { Write-Host "  LEFT BEHIND $gone"; $fail++ } }
if ($second -ne 0) { Write-Host "  second run changed $second file(s); expected none"; $fail++ }
Write-Host 'Result:'; Get-ChildItem -LiteralPath $OutputDir -Recurse -File | ForEach-Object { '    ' + $_.FullName.Substring($OutputDir.Length + 1) }
Remove-Item -Recurse -Force -LiteralPath $OutputDir
if ($fail) { throw "$fail check(s) failed" }
Write-Host 'All organiser checks passed.'
