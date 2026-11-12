# decide.tests.ps1 - unit tests for Get-SupervisorAction (no WSL, no Windows state touched).
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File decide.tests.ps1   (decide.ps1 beside it), or
#        cat decide.ps1 decide.tests.ps1 | powershell.exe -NoProfile -Command -   (what the fish test does)
# Exit code is the number of failed cases.

if (-not (Get-Command Get-SupervisorAction -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot 'decide.ps1')
}

$cases = @(
    # target, holders, distroRunning, probeOk, expected
    @('running', 0, $false, $true,  'launch'),
    @('running', 0, $true,  $true,  'launch'),
    @('running', 1, $true,  $true,  'none'),
    @('running', 1, $false, $true,  'relaunch'),
    @('running', 2, $true,  $true,  'relaunch'),
    @('running', 3, $false, $true,  'relaunch'),
    @('stopped', 0, $false, $true,  'none'),
    @('stopped', 1, $true,  $true,  'teardown'),
    @('stopped', 1, $false, $true,  'teardown'),
    @('stopped', 0, $true,  $true,  'teardown'),
    @('garbage', 0, $false, $true,  'none'),
    @('',        1, $true,  $true,  'none'),
    # a failed probe is unknown, never down: no action in any state
    @('running', 0, $false, $false, 'none'),
    @('running', 1, $false, $false, 'none'),
    @('running', 2, $true,  $false, 'none'),
    @('stopped', 1, $true,  $false, 'none')
)

$fail = 0
foreach ($c in $cases) {
    $got = Get-SupervisorAction -Target $c[0] -Holders $c[1] -DistroRunning $c[2] -ProbeOk $c[3]
    if ($got -ceq $c[4]) { Write-Output ("ok   {0},{1},{2},{3} -> {4}" -f $c[0], $c[1], $c[2], $c[3], $got) }
    else { $fail++; Write-Output ("FAIL {0},{1},{2},{3} -> {4} (want {5})" -f $c[0], $c[1], $c[2], $c[3], $got, $c[4]) }
}
Write-Output ("{0} cases, {1} failed" -f $cases.Count, $fail)
exit $fail
