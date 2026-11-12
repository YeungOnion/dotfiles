# register.ps1 - install or repair the WSL keepalive supervisor task. Idempotent: a second run with the
# same inputs changes nothing and reports registered=False restarted=False.
#
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File register.ps1 -Distro <name> -Dir <install dir>
#                    [-TaskName "WSL keepalive"] [-IntervalSec 10] [-RepeatMinutes 5] [-Restart]
#   -Distro         WSL distro to keep alive (letters, digits, . _ -)
#   -Dir            install dir; wsl-supervisor.ps1 and decide.ps1 must already be in it; state goes in <Dir>\state
#   -TaskName       scheduled task to own. An existing task NOT managed by this script is exported once to
#                   <Dir>\previous-task.xml, then replaced.
#   -IntervalSec    supervisor tick
#   -RepeatMinutes  repeat trigger interval; with MultipleInstances = IgnoreNew it only starts a supervisor
#                   when none is running, which is the recovery path after a crash
#   -Restart        restart the supervisor even if the task is unchanged (the caller updated its scripts)
#
# Triggers: at logon, plus a repeat. Settings: IgnoreNew, no time limit, runs on battery.
# The task definition's signature is stored in its Description; the task is re-registered only when it differs.
# Output (last line): registered=<bool> restarted=<bool> supervisor=<ticking|silent>. Exit 1 when silent.

param(
    [Parameter(Mandatory)][string]$Distro,
    [Parameter(Mandatory)][string]$Dir,
    [string]$TaskName = 'WSL keepalive',
    [int]$IntervalSec = 10,
    [int]$RepeatMinutes = 5,
    [switch]$Restart
)

$ErrorActionPreference = 'Stop'
if ($Distro -notmatch '^[A-Za-z0-9._-]+$') { throw "bad distro name '$Distro'" }
if ($TaskName -notmatch '^[A-Za-z0-9._ -]+$') { throw "bad task name '$TaskName'" }

$state = Join-Path $Dir 'state'
$supervisor = Join-Path $Dir 'wsl-supervisor.ps1'
foreach ($f in 'wsl-supervisor.ps1', 'decide.ps1') {
    if (-not (Test-Path -LiteralPath (Join-Path $Dir $f))) { throw "missing $f in $Dir" }
}
New-Item -ItemType Directory -Force -Path $state | Out-Null
$desired = Join-Path $state 'desired'
if (-not (Test-Path -LiteralPath $desired)) { [IO.File]::WriteAllText($desired, "running`n") }

$sha = [Security.Cryptography.SHA256]::Create()
$sigSrc = "$Distro|$Dir|$TaskName|$IntervalSec|$RepeatMinutes|v1"
$sig = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($sigSrc))) -replace '-', '').Substring(0, 16).ToLower()
$managed = 'managed by chezmoi: wsl-keepalive'
$marker = "$managed sig:$sig"

function Get-SupervisorProcs {
    return ,@(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -and $_.CommandLine.Contains($supervisor) -and $_.CommandLine.Contains("-Distro $Distro") })
}

$existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue

# Keep the task we are about to replace, once.
if ($existing -and (-not ($existing.Description -like "$managed*"))) {
    $backup = Join-Path $Dir 'previous-task.xml'
    if (-not (Test-Path -LiteralPath $backup)) {
        Export-ScheduledTask -TaskName $TaskName | Set-Content -LiteralPath $backup -Encoding Unicode
        Write-Output "backed up previous task to $backup"
    }
}

$registered = $false
if ((-not $existing) -or ($existing.Description -ne $marker)) {
    $arg = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$supervisor`" -Distro $Distro -StateDir `"$state`" -IntervalSec $IntervalSec"
    $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg
    $logon = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
    $repeat = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes $RepeatMinutes) -RepetitionDuration (New-TimeSpan -Days 3650)
    $set = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) `
        -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
        -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName $TaskName -Action $act -Trigger @($logon, $repeat) -Settings $set -Description $marker -Force | Out-Null
    $registered = $true
}

$since = Get-Date
$restarted = $false
if ($registered -or $Restart) {
    # Kill only the supervisor process. Stop-ScheduledTask would end the task's whole process tree and take
    # the holder (and so the distro's keepalive) down with it; the new supervisor adopts the surviving holder.
    foreach ($p in (Get-SupervisorProcs)) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
    $deadline0 = (Get-Date).AddSeconds(10)
    while (((Get-SupervisorProcs).Count -gt 0) -and ((Get-Date) -lt $deadline0)) { Start-Sleep -Milliseconds 250 }
    Start-ScheduledTask -TaskName $TaskName
    $restarted = $true
}
elseif ((Get-ScheduledTask -TaskName $TaskName).State -ne 'Running') {
    Start-ScheduledTask -TaskName $TaskName
    $restarted = $true
}

# The supervisor must be ticking: a heartbeat newer than any restart, and fresh.
$tick = Join-Path $state 'last-tick'
$ticking = $false
$deadline = (Get-Date).AddSeconds(30)
while ((Get-Date) -lt $deadline) {
    if (Test-Path -LiteralPath $tick) {
        $t = (Get-Item -LiteralPath $tick).LastWriteTime
        $fresh = ((Get-Date) - $t).TotalSeconds -lt ($IntervalSec * 3)
        if ($fresh -and ((-not $restarted) -or ($t -gt $since))) { $ticking = $true; break }
    }
    Start-Sleep -Seconds 1
}

$status = 'silent'; if ($ticking) { $status = 'ticking' }
Write-Output "registered=$registered restarted=$restarted supervisor=$status"
if (-not $ticking) { exit 1 }
