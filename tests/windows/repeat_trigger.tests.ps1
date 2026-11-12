# repeat_trigger.tests.ps1 - does a repeating Task Scheduler trigger restart a dead long-running process
# without ever stacking a second one? (This is how the WSL keepalive supervisor recovers from a crash.)
#
# Usage (Windows PowerShell, no elevation; copy this file to a Windows path first):
#   powershell -NoProfile -ExecutionPolicy Bypass -File repeat_trigger.tests.ps1 [-Task wsl-repeat-probe] [-ResultsFile <path>]
# Registers a throwaway task whose action is a sleeping PowerShell, removes it at the end.
#
# Signals: instances = powershell.exe processes whose command line carries the task's marker (CIM).
#   R1  one instance appears within 90 s of registering (repeat trigger fires the first run)
#   R2  still exactly one instance after 130 s (IgnoreNew: repeats do not stack)
#   R3  after the instance is killed a new one (new pid) appears within 90 s
# The 1-minute interval makes the Task Scheduler's own granularity the limit; the product uses 5 minutes.

param(
    [string]$Task = 'wsl-repeat-probe',
    [string]$ResultsFile = (Join-Path $env:TEMP 'repeat-trigger-results.txt')
)

$ErrorActionPreference = 'Continue'
$marker = "$Task-marker"
Remove-Item -LiteralPath $ResultsFile -ErrorAction SilentlyContinue

function Report([string]$kind, [string]$name, [string]$detail) {
    $line = '{0} {1} :: {2}' -f $kind, $name, $detail
    Write-Output $line
    Add-Content -LiteralPath $ResultsFile -Value $line
}
function Get-Instances {
    return ,@(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -like "*$marker*" -and $_.CommandLine -notlike '*repeat_trigger.tests.ps1*' })
}
function Wait-Until([scriptblock]$cond, [int]$max) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $max) {
        if (& $cond) { return [math]::Round($sw.Elapsed.TotalSeconds, 1) }
        Start-Sleep -Seconds 1
    }
    return -1
}

try {
    $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -Command `"Start-Sleep -Seconds 3600 # $marker`""
    $trg = New-ScheduledTaskTrigger -Once -At (Get-Date).AddSeconds(5) -RepetitionInterval (New-TimeSpan -Minutes 1) -RepetitionDuration (New-TimeSpan -Days 3650)
    $set = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    Register-ScheduledTask -TaskName $Task -Action $act -Trigger $trg -Settings $set | Out-Null
    Report 'OBS' 'registered' "task=$Task repetition=$((Get-ScheduledTask -TaskName $Task).Triggers[0].Repetition.Interval)"

    $t = Wait-Until { (Get-Instances).Count -eq 1 } 90
    Report $(if ($t -ge 0) { 'PASS' } else { 'FAIL' }) 'R1 first run starts' "elapsed=${t}s"

    $first = (Get-Instances | ForEach-Object { $_.ProcessId }) -join ','
    $max = 0
    for ($i = 0; $i -lt 65; $i++) { Start-Sleep -Seconds 2; $c = (Get-Instances).Count; if ($c -gt $max) { $max = $c } }
    $now = (Get-Instances | ForEach-Object { $_.ProcessId }) -join ','
    Report $(if (($max -eq 1) -and ($now -eq $first)) { 'PASS' } else { 'FAIL' }) 'R2 repeats do not stack for 130 s' "maxInstances=$max pidBefore=$first pidAfter=$now"

    foreach ($p in (Get-Instances)) { Stop-Process -Id $p.ProcessId -Force }
    Start-Sleep -Seconds 2
    $t = Wait-Until { ((Get-Instances).Count -eq 1) -and (((Get-Instances | ForEach-Object { $_.ProcessId }) -join ',') -ne $first) } 90
    Report $(if ($t -ge 0) { 'PASS' } else { 'FAIL' }) 'R3 killed instance is replaced' "elapsed=${t}s newPid=$((Get-Instances | ForEach-Object { $_.ProcessId }) -join ',')"
}
finally {
    Stop-ScheduledTask -TaskName $Task -ErrorAction SilentlyContinue
    foreach ($p in (Get-Instances)) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
    Unregister-ScheduledTask -TaskName $Task -Confirm:$false -ErrorAction SilentlyContinue
    Report 'OBS' 'cleanup' "task=$(@(Get-ScheduledTask -TaskName $Task -ErrorAction SilentlyContinue).Count) instances=$((Get-Instances).Count)"
}
