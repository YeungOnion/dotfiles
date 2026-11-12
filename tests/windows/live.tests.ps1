# live.tests.ps1 - live behaviour test of the WSL keepalive supervisor: ONE supervisor, TWO enrolled distros.
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File live.tests.ps1
#          [-DistroA probe-ka] [-DistroB probe-ka-b] [-Root C:\temp\wsl-ka-run] [-Interval 10] [-Limit 30] [-RepeatMinutes 1]
# Manual tier: never run against a real distro. Needs two disposable distros (e.g. imported Alpine minirootfs) and the
# three scripts from home/.chezmoitemplates/wsl-service/ copied into <Root>. The default names make A a prefix of B on
# purpose: "probe-ka" must never be confused with "probe-ka-b".
# It installs through register.ps1 (the product path) under the task "probe keepalive" and removes it at the end.
# Writes PASS/FAIL/OBS lines to <Root>\live-results.txt and stdout.
#
# Signals (Windows, polled every 1 s):
#   running = `wsl --list --running --quiet` lists the distro
#   holders = conhost.exe keepalive processes for exactly that distro (CIM Win32_Process)
#   sups    = powershell.exe processes running wsl-supervisor.ps1 for this state root (CIM)
#   actions = `action=... distro=<d> ` lines the supervisor logged for that distro
#   elapsed = Stopwatch seconds from the stimulus until the condition holds
# "Converges" means within -Limit seconds (default 30).

param(
    [string]$DistroA = 'probe-ka',
    [string]$DistroB = 'probe-ka-b',
    [string]$Root = 'C:\temp\wsl-ka-run',
    [int]$Interval = 10,
    [int]$Limit = 30,
    [int]$RepeatMinutes = 1
)

$ErrorActionPreference = 'Continue'
$wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
$State = Join-Path $Root 'state'
$Task = 'probe keepalive'
$register = Join-Path $Root 'register.ps1'
$resultsFile = Join-Path $Root 'live-results.txt'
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
function Test-Running([string]$d) {
    $o = Clean (& $wsl --list --running --quiet 2>&1)
    return (($o -split "`r?`n" | ForEach-Object { $_.Trim() }) -contains $d)
}
# `return ,@(...)` keeps the array from unrolling, so .Count is right for 0, 1 or many.
function Get-Holders([string]$d) {
    return ,@(Get-CimInstance Win32_Process -Filter "Name='conhost.exe'" |
        Where-Object { $_.CommandLine -like "*--headless wsl.exe -d $d --exec sleep infinity*" })
}
function Get-Sups {
    return ,@(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like "*wsl-supervisor.ps1*-StateDir `"$State`"*" })
}
function Holder-Ids([string]$d) { ((Get-Holders $d | ForEach-Object { $_.ProcessId }) -join ',') }
function Sup-Ids { ((Get-Sups | ForEach-Object { $_.ProcessId }) -join ',') }
function Test-Converged([string]$d) { return ((Test-Running $d) -and ((Get-Holders $d).Count -eq 1)) }
function Test-Down([string]$d) { return ((-not (Test-Running $d)) -and ((Get-Holders $d).Count -eq 0)) }
function Wait-Until([scriptblock]$cond, [int]$max) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $max) {
        if (& $cond) { return [math]::Round($sw.Elapsed.TotalSeconds, 1) }
        Start-Sleep -Seconds 1
    }
    return -1
}
function Set-Target([string]$d, [string]$v) {
    New-Item -ItemType Directory -Force -Path (Join-Path $State $d) | Out-Null
    [IO.File]::WriteAllText((Join-Path $State "$d\target"), "$v`n")
}
function Count-Actions([string]$d) {
    if (-not (Test-Path -LiteralPath $logFile)) { return 0 }
    return @(Select-String -LiteralPath $logFile -Pattern ('action=\S+ distro=' + [regex]::Escape($d) + ' ')).Count
}
function Count-Notes([string]$d) {
    if (-not (Test-Path -LiteralPath $logFile)) { return 0 }
    return @(Select-String -LiteralPath $logFile -Pattern ('^\S+ distro=' + [regex]::Escape($d) + ' (?!holder|terminate)')).Count
}
# Watches a distro for $seconds; returns how many polls found it running or with a holder.
function Watch-Down([string]$d, [int]$seconds) {
    $bad = 0
    for ($i = 0; $i -lt ($seconds / 2); $i++) { Start-Sleep -Seconds 2; if (-not (Test-Down $d)) { $bad++ } }
    return $bad
}
function Invoke-Register([string]$d, [switch]$Restart) {
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $register, '-Distro', $d, '-Dir', $Root, '-TaskName', $Task, '-IntervalSec', $Interval, '-RepeatMinutes', $RepeatMinutes)
    if ($Restart) { $a += '-Restart' }
    $out = (& powershell.exe @a 2>&1 | Out-String)
    return @{ Code = $LASTEXITCODE; Last = (($out -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 1)) }
}

try {
    # --- T0 baseline
    $listed = (Clean (& $wsl --list --quiet 2>&1)) -split "`r?`n" | ForEach-Object { $_.Trim() }
    foreach ($d in $DistroA, $DistroB) { if ($listed -notcontains $d) { Report 'ABORT' 'baseline' "distro $d not registered"; return } }
    Check 'T0 baseline: both distros down, no holders, no supervisor' ((Test-Down $DistroA) -and (Test-Down $DistroB) -and ((Get-Sups).Count -eq 0)) "A running=$(Test-Running $DistroA) B running=$(Test-Running $DistroB) sups=$((Get-Sups).Count)"
    New-Item -ItemType Directory -Force -Path $State | Out-Null

    # --- T1 install + enroll A, then enroll B through the same call
    $r = Invoke-Register $DistroA
    Check 'T1a register A: registers the task, starts the supervisor, enrolls A' (($r.Code -eq 0) -and ($r.Last -eq 'registered=True restarted=True enrolled=True supervisor=ticking')) "exit=$($r.Code) last='$($r.Last)'"
    $t = Wait-Until { Test-Converged $DistroA } $Limit
    Check "T1b A converges within ${Limit}s" ($t -ge 0) "elapsed=${t}s holder=$(Holder-Ids $DistroA)"
    $sup1 = Sup-Ids
    $r = Invoke-Register $DistroB
    Check 'T1c register B only enrolls: same task, no restart' (($r.Last -eq 'registered=False restarted=False enrolled=True supervisor=ticking') -and ((Sup-Ids) -eq $sup1)) "last='$($r.Last)' sup=$sup1->$(Sup-Ids)"
    $t = Wait-Until { Test-Converged $DistroB } $Limit
    Check "T1d B (prefix collision with A) converges within ${Limit}s, each with exactly its own holder" (($t -ge 0) -and ((Get-Holders $DistroA).Count -eq 1) -and ((Holder-Ids $DistroA) -ne (Holder-Ids $DistroB))) "elapsed=${t}s A=$(Holder-Ids $DistroA) B=$(Holder-Ids $DistroB)"
    $trg = (Get-ScheduledTask -TaskName $Task).Triggers
    Check 'T1e task has a logon trigger and a repeat trigger' ((@($trg | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger' }).Count -eq 1) -and (@($trg | Where-Object { $_.Repetition.Interval }).Count -eq 1)) "triggers=$(@($trg).Count)"

    # --- T2 register is idempotent; -Restart keeps both holders
    $ha = Holder-Ids $DistroA; $hb = Holder-Ids $DistroB
    $ra = Invoke-Register $DistroA; $rb = Invoke-Register $DistroB
    Check 'T2a rerun of both changes nothing (same supervisor, same holders)' ((($ra.Last -eq 'registered=False restarted=False enrolled=False supervisor=ticking') -and ($rb.Last -eq $ra.Last)) -and ((Sup-Ids) -eq $sup1) -and ((Holder-Ids $DistroA) -eq $ha) -and ((Holder-Ids $DistroB) -eq $hb)) "A='$($ra.Last)' B='$($rb.Last)'"
    $r = Invoke-Register $DistroA -Restart
    Check 'T2b -Restart replaces the supervisor, both holders kept' (($r.Last -eq 'registered=False restarted=True enrolled=False supervisor=ticking') -and ((Sup-Ids) -ne $sup1) -and ((Get-Sups).Count -eq 1) -and ((Holder-Ids $DistroA) -eq $ha) -and ((Holder-Ids $DistroB) -eq $hb)) "last='$($r.Last)' sup=$sup1->$(Sup-Ids)"
    $a0 = Count-Actions $DistroA; $b0 = Count-Actions $DistroB
    Start-Sleep -Seconds ($Interval * 3)
    Check 'T2c converged: no action logged for either distro over 3 ticks' (((Count-Actions $DistroA) -eq $a0) -and ((Count-Actions $DistroB) -eq $b0)) "A+$((Count-Actions $DistroA) - $a0) B+$((Count-Actions $DistroB) - $b0)"
    Start-ScheduledTask -TaskName $Task
    Start-Sleep -Seconds ($Interval + 5)
    Check 'T2d second task start is ignored (one supervisor)' ((Get-Sups).Count -eq 1) "sups=$((Get-Sups).Count) taskState=$((Get-ScheduledTask -TaskName $Task).State)"

    # --- T3 terminate A twice: A relaunched with a new holder, B untouched
    for ($i = 1; $i -le 2; $i++) {
        $old = Holder-Ids $DistroA; $hb = Holder-Ids $DistroB
        & $wsl --terminate $DistroA | Out-Null
        $t = Wait-Until { (Test-Converged $DistroA) -and ((Holder-Ids $DistroA) -ne $old) } $Limit
        Check "T3.$i terminate A -> relaunched within ${Limit}s, B untouched" (($t -ge 0) -and ((Holder-Ids $DistroB) -eq $hb) -and (Test-Running $DistroB)) "elapsed=${t}s A=$old->$(Holder-Ids $DistroA) B=$hb->$(Holder-Ids $DistroB)"
    }

    # --- T4 duplicate holder for A collapses; B untouched
    $hb = Holder-Ids $DistroB
    Start-Process conhost.exe -ArgumentList '--headless', 'wsl.exe', '-d', $DistroA, '--exec', 'sleep', 'infinity' -WindowStyle Hidden | Out-Null
    Start-Sleep -Seconds 2
    $dup = (Get-Holders $DistroA).Count
    $t = Wait-Until { Test-Converged $DistroA } $Limit
    Check "T4 duplicate holder for A (had $dup) collapsed within ${Limit}s, B holder kept" (($dup -ge 2) -and ($t -ge 0) -and ((Holder-Ids $DistroB) -eq $hb)) "elapsed=${t}s A=$(Holder-Ids $DistroA) B=$hb->$(Holder-Ids $DistroB)"

    # --- T5 intentional stop of A: down, stays down, B untouched
    $hb = Holder-Ids $DistroB
    Set-Target $DistroA 'stopped'
    $t = Wait-Until { Test-Down $DistroA } $Limit
    Check "T5a stopped A -> down, no holder within ${Limit}s" ($t -ge 0) "elapsed=${t}s"
    $actBefore = Count-Actions $DistroA; $actB = Count-Actions $DistroB
    $bad = Watch-Down $DistroA 40
    Check 'T5b A stays down 40 s with the supervisor idle for A; B undisturbed' (($bad -eq 0) -and ((Count-Actions $DistroA) -eq $actBefore) -and ((Count-Actions $DistroB) -eq $actB) -and ((Holder-Ids $DistroB) -eq $hb) -and (Test-Running $DistroB)) "violations=$bad A+$((Count-Actions $DistroA) - $actBefore) B+$((Count-Actions $DistroB) - $actB) B=$hb->$(Holder-Ids $DistroB)"
    Set-Target $DistroA 'running'
    $t = Wait-Until { Test-Converged $DistroA } $Limit
    Check "T5c A running again -> converges within ${Limit}s" ($t -ge 0) "elapsed=${t}s"

    # --- T6 stop B instead: A untouched
    $ha = Holder-Ids $DistroA
    Set-Target $DistroB 'stopped'
    $t = Wait-Until { Test-Down $DistroB } $Limit
    Check "T6a stopped B -> down within ${Limit}s, A holder kept" (($t -ge 0) -and ((Holder-Ids $DistroA) -eq $ha) -and (Test-Running $DistroA)) "elapsed=${t}s A=$ha->$(Holder-Ids $DistroA)"
    Set-Target $DistroB 'running'
    $t = Wait-Until { Test-Converged $DistroB } $Limit
    Check "T6b B running again -> converges within ${Limit}s" ($t -ge 0) "elapsed=${t}s"

    # --- T7 unreadable target on A + terminated: left alone (noted once); B undisturbed
    $hb = Holder-Ids $DistroB
    Set-Target $DistroA 'garbage'
    & $wsl --terminate $DistroA | Out-Null
    $notes0 = Count-Notes $DistroA
    $bad = Watch-Down $DistroA 24
    Check 'T7a bad target + terminated: A not relaunched for 24 s, reason logged once, B undisturbed' (($bad -eq 0) -and (((Count-Notes $DistroA) - $notes0) -le 1) -and ((Holder-Ids $DistroB) -eq $hb)) "violations=$bad newNotes=$((Count-Notes $DistroA) - $notes0)"
    Set-Target $DistroA 'running'
    $t = Wait-Until { Test-Converged $DistroA } $Limit
    Check "T7b valid target again -> A converges within ${Limit}s" ($t -ge 0) "elapsed=${t}s"

    # --- T8 enrolled but unknown to WSL, and a directory without a target: left alone
    Set-Target 'ghost' 'running'
    New-Item -ItemType Directory -Force -Path (Join-Path $State 'empty') | Out-Null
    Start-Sleep -Seconds ($Interval * 2 + 2)
    Check 'T8 unregistered distro is not launched (noted once); a directory without target is ignored' (((Get-Holders 'ghost').Count -eq 0) -and ((Count-Actions 'ghost') -eq 0) -and ((Count-Notes 'ghost') -eq 1) -and ((Count-Notes 'empty') -eq 0)) "ghostHolders=$((Get-Holders 'ghost').Count) ghostActions=$(Count-Actions 'ghost') ghostNotes=$(Count-Notes 'ghost') emptyNotes=$(Count-Notes 'empty')"
    Remove-Item -LiteralPath (Join-Path $State 'ghost'), (Join-Path $State 'empty') -Recurse -ErrorAction SilentlyContinue

    # --- T9 supervisor killed: holders survive, the repeat trigger starts a new one that adopts both
    $ha = Holder-Ids $DistroA; $hb = Holder-Ids $DistroB
    foreach ($s in (Get-Sups)) { Stop-Process -Id $s.ProcessId -Force }
    Start-Sleep -Seconds 5
    Report 'OBS' 'T9a supervisor killed' "holdersSurvive=$(((Holder-Ids $DistroA) -eq $ha) -and ((Holder-Ids $DistroB) -eq $hb)) taskState=$((Get-ScheduledTask -TaskName $Task).State)"
    $limit9 = $RepeatMinutes * 60 + 30
    $t = Wait-Until { (Get-Sups).Count -eq 1 } $limit9
    Check "T9b repeat trigger restarts a killed supervisor within ${limit9}s" ($t -ge 0) "elapsed=${t}s"
    if ($t -lt 0) { Start-ScheduledTask -TaskName $Task; Start-Sleep -Seconds 3 }
    Start-Sleep -Seconds ($Interval * 2 + 2)
    Check 'T9c the new supervisor adopts both surviving holders (same pids, one each, one supervisor)' (((Holder-Ids $DistroA) -eq $ha) -and ((Holder-Ids $DistroB) -eq $hb) -and ((Get-Sups).Count -eq 1)) "A=$ha->$(Holder-Ids $DistroA) B=$hb->$(Holder-Ids $DistroB) sups=$((Get-Sups).Count)"
}
finally {
    # --- cleanup: always (the distros themselves are left for the caller to unregister)
    Stop-ScheduledTask -TaskName $Task -ErrorAction SilentlyContinue
    foreach ($s in (Get-Sups)) { Stop-Process -Id $s.ProcessId -Force -ErrorAction SilentlyContinue }
    foreach ($d in $DistroA, $DistroB) {
        foreach ($h in (Get-Holders $d)) { & taskkill.exe /PID $h.ProcessId /T /F 2>&1 | Out-Null }
        & $wsl --terminate $d 2>&1 | Out-Null
    }
    Unregister-ScheduledTask -TaskName $Task -Confirm:$false -ErrorAction SilentlyContinue
    Report 'OBS' 'cleanup' "task=$(@(Get-ScheduledTask -TaskName $Task -ErrorAction SilentlyContinue).Count) holders=$((Get-Holders $DistroA).Count + (Get-Holders $DistroB).Count) sups=$((Get-Sups).Count) running=$((Test-Running $DistroA) -or (Test-Running $DistroB))"
}
