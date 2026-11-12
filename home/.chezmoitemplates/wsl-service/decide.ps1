# decide.ps1 - pure decision function for the WSL keepalive supervisor (prototype).
#
# Get-SupervisorAction maps what is wanted and what was observed to one action.
#   -Target       'running' | 'stopped' | anything else (unreadable state)
#   -Holders       number of keepalive holder processes found for the distro
#   -DistroRunning whether `wsl --list --running` lists the distro
#   -ProbeOk       $false when any observation failed (wsl.exe/CIM error, bad target file)
# Returns: none | launch | relaunch | teardown
#   launch    no holder: start one
#   relaunch  kill every holder (and its tree), start one (duplicates, or holder without a running distro)
#   teardown  kill every holder, then `wsl --terminate`
# A failed probe is "unknown", never "down": it always returns none.

function Get-SupervisorAction {
    param(
        [string]$Target,
        [int]$Holders,
        [bool]$DistroRunning,
        [bool]$ProbeOk
    )
    if (-not $ProbeOk) { return 'none' }
    switch ($Target) {
        'running' {
            if ($Holders -eq 0) { return 'launch' }
            if ($Holders -eq 1 -and $DistroRunning) { return 'none' }
            return 'relaunch'
        }
        'stopped' {
            if ($Holders -gt 0 -or $DistroRunning) { return 'teardown' }
            return 'none'
        }
        default { return 'none' }
    }
}
