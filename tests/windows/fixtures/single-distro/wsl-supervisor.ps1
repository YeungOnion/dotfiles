# wsl-supervisor.ps1 - prototype WSL keepalive supervisor (reconcile loop).
#
# Usage: powershell -File wsl-supervisor.ps1 -Distro <name> -StateDir <dir> [-IntervalSec 10] [-MaxTicks N]
#   -Distro       WSL distro to keep alive
#   -StateDir     holds `desired` (input), `last-tick` (heartbeat) and `supervisor.log`
#   -IntervalSec  seconds between ticks
#   -MaxTicks     stop after N ticks (0 = run forever); for tests
#
# <StateDir>\desired holds `running` (assumed when the file is missing) or `stopped`.
# Any other content means "unknown": the tick does nothing and logs it.
# Single instance comes from the scheduled task (MultipleInstances = IgnoreNew), not from this script.
# The holder is `conhost.exe --headless wsl.exe -d <distro> --exec sleep infinity`; an existing holder
# is adopted, never duplicated.

param(
    [Parameter(Mandatory)][string]$Distro,
    [Parameter(Mandatory)][string]$StateDir,
    [int]$IntervalSec = 10,
    [int]$MaxTicks = 0
)

. (Join-Path $PSScriptRoot 'decide.ps1')

New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
$wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
$logFile = Join-Path $StateDir 'supervisor.log'

function Write-Log([string]$msg) {
    try { Add-Content -LiteralPath $logFile -Value ('{0} {1}' -f (Get-Date).ToString('o'), $msg) } catch { }
}

function Read-Desired {
    $f = Join-Path $StateDir 'desired'
    if (-not (Test-Path -LiteralPath $f)) { return @{ Value = 'running'; Ok = $true } }
    $v = ([IO.File]::ReadAllText($f)).Trim()
    if ($v -ceq 'running' -or $v -ceq 'stopped') { return @{ Value = $v; Ok = $true } }
    return @{ Value = $v; Ok = $false }
}

function Get-DistroState {
    $out = & $wsl --list --running --quiet 2>&1 | Out-String
    $code = $LASTEXITCODE
    $text = $out -replace "`0", ''
    $none = $text -match 'no running'
    if ($code -ne 0 -and -not $none) {
        Write-Log "probe failed: wsl --list --running exit=$code"
        return @{ Ok = $false; Running = $false }
    }
    $names = $text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ }
    return @{ Ok = $true; Running = ((-not $none) -and ($names -contains $Distro)) }
}

function Get-Holders {
    return ,@(Get-CimInstance Win32_Process -Filter "Name='conhost.exe'" -ErrorAction Stop |
        Where-Object { $_.CommandLine -like "*--headless wsl.exe -d $Distro --exec sleep infinity*" })
}

function Stop-Holders($holders) {
    foreach ($h in $holders) { & taskkill.exe /PID $h.ProcessId /T /F 2>&1 | Out-Null }
}

function Start-Holder {
    $p = Start-Process conhost.exe -ArgumentList '--headless', 'wsl.exe', '-d', $Distro, '--exec', 'sleep', 'infinity' -WindowStyle Hidden -PassThru
    Write-Log "holder launched pid=$($p.Id)"
}

Write-Log "supervisor start distro=$Distro interval=${IntervalSec}s pid=$PID"
$tick = 0
while ($true) {
    try {
        $d = Read-Desired
        $r = Get-DistroState
        $h = Get-Holders   # already an array (return ,@(...)); wrapping again makes the count always 1
        $ok = $d.Ok -and $r.Ok
        if (-not $d.Ok) { Write-Log "desired unreadable: '$($d.Value)'" }
        $action = Get-SupervisorAction -Desired $d.Value -Holders $h.Count -DistroRunning $r.Running -ProbeOk $ok
        if ($action -ne 'none') {
            Write-Log "action=$action desired=$($d.Value) holders=$($h.Count) distroRunning=$($r.Running)"
            switch ($action) {
                'launch'   { Start-Holder }
                'relaunch' { Stop-Holders $h; Start-Holder }
                'teardown' { Stop-Holders $h; & $wsl --terminate $Distro 2>&1 | Out-Null; Write-Log "terminate exit=$LASTEXITCODE" }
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
