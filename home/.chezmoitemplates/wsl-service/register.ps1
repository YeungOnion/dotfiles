# register.ps1 - install or repair the WSL keepalive supervisor task and enroll a distro. Idempotent: a second
# run with the same inputs changes nothing and ends with
#   registered=False restarted=False enrolled=False supervisor=ticking
#
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File register.ps1 -Distro <name> -Dir <install dir>
#                    [-TaskName "WSL keepalive"] [-IntervalSec 10] [-RepeatMinutes 5] [-Restart]
#   -Distro         the distro to enroll, i.e. to keep alive (letters, digits, . _ -). Each distro's own chezmoi
#                   calls this with its own name; there is no machine-wide list.
#   -Dir            install dir; wsl-supervisor.ps1 and decide.ps1 must already be in it. State root: <Dir>\state.
#   -TaskName       the one supervisor task. An existing task of that name NOT managed by this script is exported
#                   once to <Dir>\previous-task.xml, then replaced.
#   -IntervalSec    supervisor tick
#   -RepeatMinutes  repeat trigger interval; with MultipleInstances = IgnoreNew it only starts a supervisor when
#                   none is running, which is the recovery path after a crash
#   -Restart        restart the supervisor even if the task is unchanged (the caller updated its scripts)
#
# State: <Dir>\state\<distro>\target holds running|stopped; enrolling seeds `running` when the file is missing.
# Migration from the single-distro layout (one supervisor started with `-Distro X -StateDir <Dir>\state`, state in
# the flat <Dir>\state\target or its older name `desired`): the flat file moves to <Dir>\state\X\target, once,
# after the old supervisor is stopped, so a `stopped` survives. X is read from the old task's arguments, else -Distro.
# The holder survives the supervisor restart and is adopted by the new supervisor.
#
# Triggers: at logon, plus a repeat. Settings: IgnoreNew, no time limit, runs on battery.
# The task definition's signature is stored in its Description; the task is re-registered only when it differs.
# Output (last line): registered=<bool> restarted=<bool> enrolled=<bool> supervisor=<ticking|silent>. Exit 1 when silent.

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

$stateRoot = Join-Path $Dir 'state'
$supervisor = Join-Path $Dir 'wsl-supervisor.ps1'
foreach ($f in 'wsl-supervisor.ps1', 'decide.ps1') {
    if (-not (Test-Path -LiteralPath (Join-Path $Dir $f))) { throw "missing $f in $Dir" }
}
New-Item -ItemType Directory -Force -Path $stateRoot | Out-Null

$sha = [Security.Cryptography.SHA256]::Create()
$sigSrc = "$Dir|$TaskName|$IntervalSec|$RepeatMinutes|v3"   # no distro: enrolling another distro keeps the task
$sig = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($sigSrc))) -replace '-', '').Substring(0, 16).ToLower()
$managed = 'managed by chezmoi: wsl-keepalive'
$marker = "$managed sig:$sig"

function Get-SupervisorProcs {
    return ,@(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -and $_.CommandLine.Contains($supervisor) })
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

# The distro the single-distro supervisor served, from the old task's arguments.
$legacyDistro = $Distro
if ($existing) {
    $oldArgs = ($existing.Actions | ForEach-Object { $_.Arguments }) -join ' '
    if ($oldArgs -match '-Distro (\S+)') { $legacyDistro = $Matches[1] }
}

$registered = $false
if ((-not $existing) -or ($existing.Description -ne $marker)) {
    $arg = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$supervisor`" -StateDir `"$stateRoot`" -IntervalSec $IntervalSec"
    $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg
    $logon = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
    $repeat = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes $RepeatMinutes) -RepetitionDuration (New-TimeSpan -Days 3650)
    $set = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) `
        -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
        -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName $TaskName -Action $act -Trigger @($logon, $repeat) -Settings $set -Description $marker -Force | Out-Null
    $registered = $true
}

# Run after any old supervisor is stopped and before a new one starts: an old supervisor treats a missing
# file as "running", which would undo a `stopped` that was just migrated. Returns $true when it enrolled $Distro.
function Initialize-State {
    foreach ($name in 'target', 'desired') {   # `desired` was the file's name before it became `target`
        $flat = Join-Path $stateRoot $name
        if (Test-Path -LiteralPath $flat -PathType Leaf) {
            $destDir = Join-Path $stateRoot $legacyDistro
            $dest = Join-Path $destDir 'target'
            New-Item -ItemType Directory -Force -Path $destDir | Out-Null
            if (-not (Test-Path -LiteralPath $dest)) { Move-Item -LiteralPath $flat -Destination $dest }
            else { Remove-Item -LiteralPath $flat }
        }
    }
    $own = Join-Path (Join-Path $stateRoot $Distro) 'target'
    if (-not (Test-Path -LiteralPath $own)) {
        New-Item -ItemType Directory -Force -Path (Split-Path $own) | Out-Null
        [IO.File]::WriteAllText($own, "running`n")
        return $true
    }
    return $false
}

$since = Get-Date
$restarted = $false
$needStart = $false
if ($registered -or $Restart) {
    # Kill only the supervisor process. Stop-ScheduledTask would end the task's whole process tree and take
    # the holders (and so the distros' keepalive) down with it; the new supervisor adopts the surviving holders.
    foreach ($p in (Get-SupervisorProcs)) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
    $deadline0 = (Get-Date).AddSeconds(10)
    while (((Get-SupervisorProcs).Count -gt 0) -and ((Get-Date) -lt $deadline0)) { Start-Sleep -Milliseconds 250 }
    $needStart = $true
}
elseif ((Get-ScheduledTask -TaskName $TaskName).State -ne 'Running') {
    $needStart = $true
}
$enrolled = Initialize-State
if ($needStart) {
    Start-ScheduledTask -TaskName $TaskName
    $restarted = $true
}

# The supervisor must be ticking: a heartbeat newer than any restart, and fresh.
$tick = Join-Path $stateRoot 'last-tick'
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
Write-Output "registered=$registered restarted=$restarted enrolled=$enrolled supervisor=$status"
if (-not $ticking) { exit 1 }
