# wsl-supervisor.ps1 - WSL keepalive supervisor: one reconcile loop over every enrolled distro.
#
# Usage: powershell -File wsl-supervisor.ps1 -StateDir <dir> [-IntervalSec 10] [-MaxTicks N]
#   -StateDir     state root. Each subdirectory <StateDir>\<distro> holding a `target` file enrolls that distro;
#                 the directory name is the distro name. <StateDir>\last-tick (heartbeat) and
#                 <StateDir>\supervisor.log belong to the supervisor.
#   -IntervalSec  seconds between ticks
#   -MaxTicks     stop after N ticks (0 = run forever); for tests
#
# <StateDir>\<distro>\target holds `running` or `stopped`. Anything else, or a distro WSL does not know, is
# "unknown": that distro is left alone (the reason is logged once, not every tick).
# Single instance comes from the scheduled task (MultipleInstances = IgnoreNew), not from this script.
# The holder per distro is `conhost.exe --headless wsl.exe -d <distro> --exec sleep infinity`, matched by exact
# distro name ("probe-ka" is not "probe-ka-b"); an existing holder is adopted, never duplicated.

param(
    [Parameter(Mandatory)][string]$StateDir,
    [int]$IntervalSec = 10,
    [int]$MaxTicks = 0
)

. (Join-Path $PSScriptRoot 'decide.ps1')

New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
$wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
$logFile = Join-Path $StateDir 'supervisor.log'
$notes = @{}   # distro -> last "left alone" reason, so a standing condition is logged once

function Write-Log([string]$msg) {
    try { Add-Content -LiteralPath $logFile -Value ('{0} {1}' -f (Get-Date).ToString('o'), $msg) } catch { }
}

function Set-Note([string]$distro, [string]$note) {
    if ($notes[$distro] -ne $note) {
        $notes[$distro] = $note
        if ($note) { Write-Log "distro=$distro $note" } else { Write-Log "distro=$distro ok again" }
    }
}

# Names from `wsl --list`, or $null when the call failed (unknown, not "empty").
function Get-WslNames([string[]]$flags) {
    $out = & $wsl @flags 2>&1 | Out-String
    $code = $LASTEXITCODE
    $text = $out -replace "`0", ''
    if ($text -match 'no running distributions|no installed distributions') { return ,@() }
    if ($code -ne 0) { Write-Log "probe failed: wsl $($flags -join ' ') exit=$code"; return $null }
    return ,@($text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

# distro -> keepalive holder processes. return ,@() / hashtable: callers use the result as is.
function Get-HolderMap {
    $map = @{}
    foreach ($p in (Get-CimInstance Win32_Process -Filter "Name='conhost.exe'" -ErrorAction Stop)) {
        if ($p.CommandLine -match '--headless wsl\.exe -d (\S+) --exec sleep infinity') {
            $d = $Matches[1]
            if (-not $map.ContainsKey($d)) { $map[$d] = @() }
            $map[$d] += $p
        }
    }
    return $map
}

function Read-Target([string]$distro) {
    $f = Join-Path (Join-Path $StateDir $distro) 'target'
    if (-not (Test-Path -LiteralPath $f)) { return @{ Present = $false; Ok = $false; Value = '' } }
    $v = ([IO.File]::ReadAllText($f)).Trim()
    return @{ Present = $true; Ok = (($v -ceq 'running') -or ($v -ceq 'stopped')); Value = $v }
}

function Stop-Holders($holders) {
    foreach ($h in $holders) { & taskkill.exe /PID $h.ProcessId /T /F 2>&1 | Out-Null }
}

function Start-Holder([string]$distro) {
    $p = Start-Process conhost.exe -ArgumentList '--headless', 'wsl.exe', '-d', $distro, '--exec', 'sleep', 'infinity' -WindowStyle Hidden -PassThru
    Write-Log "distro=$distro holder launched pid=$($p.Id)"
}

function Update-Distro([string]$distro, $registered, $running, $holderMap) {
    $t = Read-Target $distro
    if (-not $t.Present) { return }   # a directory without a target file is not enrolled
    if (-not $t.Ok) { Set-Note $distro "target unreadable: '$($t.Value)', left alone"; return }
    if ($registered -notcontains $distro) { Set-Note $distro 'not registered with WSL, left alone'; return }
    Set-Note $distro ''
    $h = @(); if ($holderMap.ContainsKey($distro)) { $h = $holderMap[$distro] }
    $action = Get-SupervisorAction -Target $t.Value -Holders $h.Count -DistroRunning ($running -contains $distro) -ProbeOk $true
    if ($action -eq 'none') { return }
    Write-Log "action=$action distro=$distro target=$($t.Value) holders=$($h.Count) distroRunning=$($running -contains $distro)"
    switch ($action) {
        'launch'   { Start-Holder $distro }
        'relaunch' { Stop-Holders $h; Start-Holder $distro }
        'teardown' { Stop-Holders $h; & $wsl --terminate $distro 2>&1 | Out-Null; Write-Log "distro=$distro terminate exit=$LASTEXITCODE" }
    }
}

Write-Log "supervisor start interval=${IntervalSec}s pid=$PID"
$tick = 0
while ($true) {
    try {
        # Observe once per tick. A failed observation is unknown, never "down": the tick does nothing.
        $registered = Get-WslNames @('--list', '--quiet')
        $running = Get-WslNames @('--list', '--running', '--quiet')
        $holderMap = Get-HolderMap
        if (($null -ne $registered) -and ($null -ne $running)) {
            foreach ($dir in (Get-ChildItem -LiteralPath $StateDir -Directory)) {
                if ($dir.Name -notmatch '^[A-Za-z0-9._-]+$') { continue }
                try { Update-Distro $dir.Name $registered $running $holderMap }
                catch { Write-Log "distro=$($dir.Name) tick error: $($_.Exception.Message)" }
            }
        }
    } catch {
        Write-Log "tick error: $($_.Exception.Message)"
    }
    try { [IO.File]::WriteAllText((Join-Path $StateDir 'last-tick'), (Get-Date).ToString('o')) } catch { }
    $tick++
    if ($MaxTicks -gt 0 -and $tick -ge $MaxTicks) { break }
    Start-Sleep -Seconds $IntervalSec
}
Write-Log "supervisor exit after $tick ticks"
