# cleanup.ps1 - stop and remove what a keepalive test created. Scoped: it only touches the given state root,
# the given distros (exact names, never prefixes) and the given task.
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File cleanup.ps1 -Root <dir> -Distros a,b -Task "name"
#   -Root     the test's install dir (its wsl-supervisor.ps1 and live.tests.ps1 live here, state in <Root>\state)
#   -Distros  distro names whose keepalive holders to kill and which to terminate (not unregistered)
#   -Task     the scheduled task to stop and unregister
# Kills: supervisor processes for <Root>\state, a live.tests.ps1 run from <Root>, holders of the named distros.
# Does NOT unregister distros or delete files. Prints what remains, as counts.

param(
    [Parameter(Mandatory)][string]$Root,
    [Parameter(Mandatory)][string[]]$Distros,
    [Parameter(Mandatory)][string]$Task
)

$wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
$state = Join-Path $Root 'state'
$liveTest = Join-Path $Root 'live.tests.ps1'

function Get-Mine {
    return ,@(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -and ($_.CommandLine.Contains("-StateDir `"$state`"") -or $_.CommandLine.Contains($liveTest)) })
}
function Get-Holders([string]$d) {
    return ,@(Get-CimInstance Win32_Process -Filter "Name='conhost.exe'" |
        Where-Object { $_.CommandLine -like "*--headless wsl.exe -d $d --exec sleep infinity*" })
}

Stop-ScheduledTask -TaskName $Task -ErrorAction SilentlyContinue
foreach ($p in (Get-Mine)) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
foreach ($d in $Distros) {
    foreach ($h in (Get-Holders $d)) { & taskkill.exe /PID $h.ProcessId /T /F 2>&1 | Out-Null }
    & $wsl --terminate $d 2>&1 | Out-Null
}
Unregister-ScheduledTask -TaskName $Task -Confirm:$false -ErrorAction SilentlyContinue

$holders = 0; foreach ($d in $Distros) { $holders += (Get-Holders $d).Count }
$o = ((& $wsl --list --running --quiet 2>&1 | Out-String) -replace "`0", '')
$running = @($Distros | Where-Object { (($o -split "`r?`n" | ForEach-Object { $_.Trim() }) -contains $_) }).Count
Write-Output "remaining: tasks=$(@(Get-ScheduledTask -TaskName $Task -ErrorAction SilentlyContinue).Count) holders=$holders supervisors/tests=$((Get-Mine).Count) distrosRunning=$running"
