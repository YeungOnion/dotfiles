# migrate.tests.ps1 - upgrade from the single-distro keepalive install to the one-supervisor layout.
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File migrate.tests.ps1 [-Distro probe-ka] [-Root C:\temp\wsl-ka-mig] [-Interval 10] [-Limit 30]
# Manual tier: one disposable distro. <Root> must contain the CURRENT decide.ps1, wsl-supervisor.ps1, register.ps1
# (from home/.chezmoitemplates/wsl-service/) in <Root>\new\ and the frozen old ones (tests/windows/fixtures/single-distro/)
# in <Root>\old\. The install dir is <Root>\inst, as on a real machine: old scripts first, then the current scripts
# copied over them and `register.ps1 -Restart` run, which is exactly what chezmoi script 09 does on an upgrade.
# Scenario A: the old install is running -> the holder survives (adopted), the flat state moves, one new supervisor.
# Scenario B: the old install was deliberately stopped -> it stays stopped, the stop carried to <state>\<distro>\target.
# Writes PASS/FAIL/OBS lines to <Root>\migrate-results.txt and stdout. Removes what it creates (not the distro).

param(
    [string]$Distro = 'probe-ka',
    [string]$Root = 'C:\temp\wsl-ka-mig',
    [int]$Interval = 10,
    [int]$Limit = 30
)

$ErrorActionPreference = 'Continue'
$wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
$Inst = Join-Path $Root 'inst'
$State = Join-Path $Inst 'state'
$Task = "$Distro migrate keepalive"
$resultsFile = Join-Path $Root 'migrate-results.txt'
$logFile = Join-Path $State 'supervisor.log'
Remove-Item -LiteralPath $resultsFile -ErrorAction SilentlyContinue

function Report([string]$kind, [string]$name, [string]$detail) {
    $line = '{0} {1} :: {2}' -f $kind, $name, $detail
    Write-Output $line
    Add-Content -LiteralPath $resultsFile -Value $line
}
function Check([string]$name, [bool]$ok, [string]$detail) {
    $kind = 'FAIL'; if ($ok) { $kind = 'PASS' }
    Report $kind $name $detail
}
function Clean($t) { ($t | Out-String) -replace "`0", '' }
function Test-Running {
    $o = Clean (& $wsl --list --running --quiet 2>&1)
    return (($o -split "`r?`n" | ForEach-Object { $_.Trim() }) -contains $Distro)
}
function Get-Holders {
    return ,@(Get-CimInstance Win32_Process -Filter "Name='conhost.exe'" |
        Where-Object { $_.CommandLine -like "*--headless wsl.exe -d $Distro --exec sleep infinity*" })
}
function Get-Sups {
    return ,@(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like "*wsl-supervisor.ps1*-StateDir `"$State`"*" })
}
function Holder-Ids { ((Get-Holders | ForEach-Object { $_.ProcessId }) -join ',') }
function Test-Converged { return ((Test-Running) -and ((Get-Holders).Count -eq 1)) }
function Test-Down { return ((-not (Test-Running)) -and ((Get-Holders).Count -eq 0)) }
function Wait-Until([scriptblock]$cond, [int]$max) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $max) {
        if (& $cond) { return [math]::Round($sw.Elapsed.TotalSeconds, 1) }
        Start-Sleep -Seconds 1
    }
    return -1
}
function Run-Register([string]$script, [switch]$Restart) {
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script, '-Distro', $Distro, '-Dir', $Inst, '-TaskName', $Task, '-IntervalSec', $Interval)
    if ($Restart) { $a += '-Restart' }
    $out = (& powershell.exe @a 2>&1 | Out-String)
    return @{ Code = $LASTEXITCODE; Last = (($out -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 1)) }
}
function Reset-Install {
    Stop-ScheduledTask -TaskName $Task -ErrorAction SilentlyContinue
    foreach ($s in (Get-Sups)) { Stop-Process -Id $s.ProcessId -Force -ErrorAction SilentlyContinue }
    foreach ($h in (Get-Holders)) { & taskkill.exe /PID $h.ProcessId /T /F 2>&1 | Out-Null }
    & $wsl --terminate $Distro 2>&1 | Out-Null
    Unregister-ScheduledTask -TaskName $Task -Confirm:$false -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $Inst -Recurse -Force -ErrorAction SilentlyContinue
}
function Install-Old {
    New-Item -ItemType Directory -Force -Path $Inst | Out-Null
    Copy-Item -Path (Join-Path $Root 'old\*.ps1') -Destination $Inst -Force
    return (Run-Register (Join-Path $Inst 'register.ps1'))
}
function Upgrade {
    Copy-Item -Path (Join-Path $Root 'new\*.ps1') -Destination $Inst -Force
    return (Run-Register (Join-Path $Inst 'register.ps1') -Restart)
}
function Read-File([string]$p) { if (Test-Path -LiteralPath $p) { return ([IO.File]::ReadAllText($p)).Trim() } return '(missing)' }

try {
    $listed = (Clean (& $wsl --list --quiet 2>&1)) -split "`r?`n" | ForEach-Object { $_.Trim() }
    if ($listed -notcontains $Distro) { Report 'ABORT' 'baseline' "distro $Distro not registered"; return }
    Reset-Install

    # ---- Scenario A: old install running
    $r = Install-Old
    Check 'A0 old install: registered and ticking' (($r.Code -eq 0) -and ($r.Last -match 'supervisor=ticking')) "exit=$($r.Code) last='$($r.Last)'"
    $t = Wait-Until { Test-Converged } $Limit
    Check "A1 old supervisor keeps the distro up (converges within ${Limit}s)" ($t -ge 0) "elapsed=${t}s holder=$(Holder-Ids)"
    $oldFlat = Test-Path -LiteralPath (Join-Path $State 'desired')
    $holder = Holder-Ids
    $oldSup = (Get-Sups | ForEach-Object { $_.ProcessId }) -join ','
    $oldArgs = (Get-Sups | ForEach-Object { $_.CommandLine }) -join ' '
    Check 'A2 starting point is the single-distro layout (flat desired, supervisor started with -Distro)' ($oldFlat -and ($oldArgs -match "-Distro $Distro")) "flatDesired=$oldFlat"

    $r = Upgrade
    $newArgs = (Get-Sups | ForEach-Object { $_.CommandLine }) -join ' '
    Check 'A3 upgrade: task re-registered, supervisor restarted, ticking' (($r.Code -eq 0) -and ($r.Last -eq 'registered=True restarted=True enrolled=False supervisor=ticking')) "exit=$($r.Code) last='$($r.Last)'"
    $newSup = (Get-Sups | ForEach-Object { $_.ProcessId }) -join ','
    Check 'A4 exactly one new supervisor, started without -Distro' (((Get-Sups).Count -eq 1) -and ($newSup -ne $oldSup) -and ($newArgs -notmatch '-Distro')) "sup=$oldSup->$newSup"
    Check 'A5 flat desired moved to <state>\<distro>\target = running' ((-not (Test-Path -LiteralPath (Join-Path $State 'desired'))) -and ((Read-File (Join-Path $State "$Distro\target")) -eq 'running')) "target=$(Read-File (Join-Path $State "$Distro\target"))"
    Check 'A6 the running holder survived the upgrade and was adopted (same pid, one holder, distro up)' (((Holder-Ids) -eq $holder) -and (Test-Running)) "holder=$holder->$(Holder-Ids)"
    $a0 = @(Select-String -LiteralPath $logFile -Pattern ('action=\S+ distro=' + [regex]::Escape($Distro) + ' ') -ErrorAction SilentlyContinue).Count
    Start-Sleep -Seconds ($Interval * 3)
    $a1 = @(Select-String -LiteralPath $logFile -Pattern ('action=\S+ distro=' + [regex]::Escape($Distro) + ' ') -ErrorAction SilentlyContinue).Count
    Check 'A7 the new supervisor takes no action on the adopted distro for 3 ticks' ($a1 -eq $a0) "actions+$($a1 - $a0)"
    $r = Run-Register (Join-Path $Inst 'register.ps1')
    Check 'A8 register again, no script change: no-op (same supervisor and holder)' (($r.Last -eq 'registered=False restarted=False enrolled=False supervisor=ticking') -and (((Get-Sups | ForEach-Object { $_.ProcessId }) -join ',') -eq $newSup) -and ((Holder-Ids) -eq $holder)) "last='$($r.Last)'"

    # ---- Scenario B: old install deliberately stopped
    Reset-Install
    $r = Install-Old
    $t = Wait-Until { Test-Converged } $Limit
    [IO.File]::WriteAllText((Join-Path $State 'desired'), "stopped`n")
    $t = Wait-Until { Test-Down } $Limit
    Check "B1 old install stopped on purpose: distro down within ${Limit}s" ($t -ge 0) "elapsed=${t}s"
    $r = Upgrade
    Check 'B2 upgrade carries the stop: <state>\<distro>\target = stopped, flat desired gone' (((Read-File (Join-Path $State "$Distro\target")) -eq 'stopped') -and (-not (Test-Path -LiteralPath (Join-Path $State 'desired')))) "target=$(Read-File (Join-Path $State "$Distro\target")) last='$($r.Last)'"
    $bad = 0
    for ($i = 0; $i -lt 20; $i++) { Start-Sleep -Seconds 2; if (-not (Test-Down)) { $bad++ } }
    Check 'B3 the distro stays down for 40 s after the upgrade (a stop survives)' ($bad -eq 0) "violations=$bad"
    [IO.File]::WriteAllText((Join-Path $State "$Distro\target"), "running`n")
    $t = Wait-Until { Test-Converged } $Limit
    Check "B4 target running -> converges within ${Limit}s" ($t -ge 0) "elapsed=${t}s"
}
finally {
    Reset-Install
    Report 'OBS' 'cleanup' "task=$(@(Get-ScheduledTask -TaskName $Task -ErrorAction SilentlyContinue).Count) holders=$((Get-Holders).Count) sups=$((Get-Sups).Count) running=$(Test-Running)"
}
