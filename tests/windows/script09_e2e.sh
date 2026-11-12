#!/bin/bash
# script09_e2e.sh - end-to-end check of chezmoi script 09 and the wsl-service CLI against throwaway distros.
# Manual tier (touches Windows): never point it at a distro you care about.
#
# Usage: bash tests/windows/script09_e2e.sh <distroA> <distroB>
#   Two disposable, already registered WSL distros. They are terminated at the end, never unregistered.
#   Use names where one is a prefix of the other (probe-ka, probe-ka-b) to also cover exact matching.
# Renders script 09 with this machine's chezmoi data (so run it on a cc host under WSL), then runs it as distro A
# with the WSL_KEEPALIVE_* overrides, which confine it to: the task "<A> e2e keepalive", C:\temp\wsl-ka-e2e and a
# temp pointer file. Distro B is enrolled and stopped through the wsl-service CLI (-d B), as another distro would be.
# Prints PASS/FAIL lines; exit code = number of FAILs.
#
# Signals: running = `wsl.exe --list --running --quiet` lists the distro; holders = conhost.exe processes with the
# keepalive command line for exactly that distro (CIM); script output lines; wsl-service output and exit codes.
set -uo pipefail

distro=${1:?usage: script09_e2e.sh <distroA> <distroB>}
distro_b=${2:?usage: script09_e2e.sh <distroA> <distroB>}
repo=$(cd "$(dirname "$0")/../.." && pwd)
ps=/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe
wslexe=/mnt/c/Windows/System32/wsl.exe
task="$distro e2e keepalive"
dir_win='C:\temp\wsl-ka-e2e'
tmp=$(mktemp -d)
fails=0
cd /

# Interop drops calls now and then (UtilAcceptVsock ... accept4 failed 110): retry, so a flap is not read as a value.
pscmd() {
    local o i
    for i in 1 2 3; do
        o=$("$ps" -NoProfile -NonInteractive -Command "$1" 2>&1 </dev/null | tr -d '\r\0' | grep -v -e 'UNC paths' -e 'CMD.EXE' -e wsl.localhost)
        case "$o" in *UtilAcceptVsock*) sleep 2; continue ;; esac
        break
    done
    printf '%s\n' "$o"
}
running() { "$wslexe" --list --running --quiet 2>&1 | tr -d '\r\0' | grep -qx "$1"; }
holders() { pscmd "@(Get-CimInstance Win32_Process -Filter \"Name='conhost.exe'\" | Where-Object { \$_.CommandLine -like '*--headless wsl.exe -d $1 --exec sleep infinity*' } | ForEach-Object { \$_.ProcessId }) -join ','" | tail -n 1; }
# \$PID excluded: this query's own powershell.exe carries the pattern in its command line.
supervisors() { pscmd "@(Get-CimInstance Win32_Process -Filter \"Name='powershell.exe'\" | Where-Object { \$_.ProcessId -ne \$PID -and \$_.CommandLine -like '*wsl-supervisor.ps1*-StateDir \"$dir_win\\state\"*' } | ForEach-Object { \$_.ProcessId }) -join ','" | tail -n 1; }
wait_for() { # <seconds> <command...>: polls once a second; prints elapsed seconds, or -1
    local max=$1 start=$SECONDS; shift
    while [ $((SECONDS - start)) -lt "$max" ]; do
        if "$@"; then echo $((SECONDS - start)); return 0; fi
        sleep 1
    done
    echo -1; return 1
}
converged() { local h; running "$1" || return 1; h=$(holders "$1"); [ -n "$h" ] && [[ "$h" != *,* ]]; }   # one holder, one CIM call
down() { ! running "$1" && [ -z "$(holders "$1")" ]; }
check() { # <name> <ok:0|1> <detail>
    if [ "$2" -eq 0 ]; then echo "PASS $1 :: $3"; else echo "FAIL $1 :: $3"; fails=$((fails + 1)); fi
}
cleanup() {
    if [ -e "/mnt/c/temp/wsl-ka-e2e/cleanup.ps1" ]; then
        "$ps" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$dir_win\\cleanup.ps1" -Root "$dir_win" -Distros "$distro,$distro_b" -Task "$task" 2>&1 </dev/null | tr -d '\r\0' | grep '^remaining'
    fi
    trash /mnt/c/temp/wsl-ka-e2e "$tmp" 2>/dev/null
    echo "OBS cleanup :: e2e dir removed=$([ -e /mnt/c/temp/wsl-ka-e2e ] && echo no || echo yes)"
}
trap cleanup EXIT

rendered=$tmp/09.sh
chezmoi execute-template < "$repo/home/.chezmoiscripts/run_onchange_after_09-wsl-keepalive.sh.tmpl" > "$rendered"
if [ ! -s "$rendered" ]; then echo "ABORT script 09 renders empty here (not a cc host under WSL)"; exit 1; fi
registered=$("$wslexe" --list --quiet 2>&1 | tr -d '\r\0')
for d in "$distro" "$distro_b"; do
    printf '%s\n' "$registered" | grep -qx "$d" || { echo "ABORT distro $d is not registered"; exit 1; }
done

export WSL_KEEPALIVE_DISTRO=$distro WSL_KEEPALIVE_TASK=$task WSL_KEEPALIVE_DIR=$dir_win
export WSL_KEEPALIVE_POINTER=$tmp/state/wsl-service/state-dir XDG_STATE_HOME=$tmp/state
cli="$repo/home/dot_local/bin/executable_wsl-service"
root_lin=$(wslpath -u "$dir_win")/state

# E1 first run installs everything and enrolls A
out1=$(bash "$rendered" 2>&1); rc=$?
cp "$repo/tests/windows/cleanup.ps1" /mnt/c/temp/wsl-ka-e2e/cleanup.ps1
[[ "$out1" == *"registered=True restarted=True enrolled=True supervisor=ticking"* ]] && [ $rc -eq 0 ]; check 'E1 first run installs the task, starts the supervisor, enrolls A' $? "rc=$rc out='$(echo "$out1" | tail -n 1)'"
t=$(wait_for 30 converged "$distro"); [ "$t" -ge 0 ]; check 'E1b A up with exactly one holder within 30s' $? "elapsed=${t}s holders=$(holders "$distro")"
[ "$(cat "$WSL_KEEPALIVE_POINTER" 2>/dev/null)" = "$root_lin" ] && [ "$(cat "$root_lin/$distro/target" 2>/dev/null)" = running ]; check 'E1c pointer names the state root and A has target=running' $? "pointer=$(cat "$WSL_KEEPALIVE_POINTER" 2>/dev/null)"

# E2 second run is a no-op
sup=$(supervisors); hold=$(holders "$distro")
out2=$(bash "$rendered" 2>&1); rc=$?
[ $rc -eq 0 ] && [[ "$out2" == "✓ wsl-keepalive up to date ($distro)" ]] && [ "$(supervisors)" = "$sup" ] && [ "$(holders "$distro")" = "$hold" ]; check 'E2 rerun is a no-op (one line, same supervisor, same holder)' $? "rc=$rc out='$out2' sup=$sup holder=$hold"

# E3 drift in a deployed file: restored, supervisor restarted, holder kept
echo '# drift' >> "$(wslpath -u "$dir_win")/decide.ps1"
out3=$(bash "$rendered" 2>&1); rc=$?
cmp -s "$repo/home/.chezmoitemplates/wsl-service/decide.ps1" "$(wslpath -u "$dir_win")/decide.ps1" && [[ "$out3" == *"files changed=1"* ]] && [[ "$out3" == *"restarted=True enrolled=False supervisor=ticking"* ]] && [ "$(supervisors)" != "$sup" ] && [ "$(holders "$distro")" = "$hold" ] && running "$distro"; check 'E3 drifted file restored, supervisor restarted, holder kept, A up' $? "rc=$rc out='$(echo "$out3" | tail -n 1)' sup=$sup->$(supervisors) holder=$hold->$(holders "$distro")"

# E4 wsl-service status for A (the CLI defaults to $WSL_DISTRO_NAME; the agent shell has none, so pass -d)
status_out=$(bash "$cli" -d "$distro" status 2>&1); rc=$?
[ $rc -eq 0 ] && [[ "$status_out" == *"supervisor: ticking"* ]] && [[ "$status_out" =~ target:\ +running ]]; check 'E4 wsl-service status sees the ticking supervisor and A running' $? "rc=$rc"

# E5 enroll B through the CLI: the one supervisor picks it up, A is untouched
hold=$(holders "$distro")
bash "$cli" -d "$distro_b" start >/dev/null 2>&1
t=$(wait_for 30 converged "$distro_b"); [ "$t" -ge 0 ]; check 'E5a wsl-service -d B start enrolls B: up with one holder within 30s' $? "elapsed=${t}s holder=$(holders "$distro_b")"
[ "$(holders "$distro")" = "$hold" ] && [ "$(holders "$distro")" != "$(holders "$distro_b")" ] && [ "$(supervisors)" != "" ] && [[ "$(supervisors)" != *,* ]]; check 'E5b A kept its holder, B has its own, still one supervisor' $? "A=$hold->$(holders "$distro") B=$(holders "$distro_b") sup=$(supervisors)"

# E6 intentional stop of A through the CLI: down in time, stays down, B untouched
holdb=$(holders "$distro_b")
bash "$cli" -d "$distro" stop --yes >/dev/null 2>&1
t=$(wait_for 30 down "$distro"); [ "$t" -ge 0 ]; check 'E6a wsl-service stop takes A down within 30s' $? "elapsed=${t}s"
bad=0; for _ in $(seq 1 12); do sleep 2; down "$distro" || bad=$((bad + 1)); done
[ "$bad" -eq 0 ] && [ "$(holders "$distro_b")" = "$holdb" ] && running "$distro_b"; check 'E6b A stays down for 24 s; B keeps its holder and stays up' $? "violations=$bad B=$holdb->$(holders "$distro_b")"
status_out=$(bash "$cli" -d "$distro" status 2>&1)
[[ "$status_out" =~ target:\ +stopped ]]; check 'E6c status shows target stopped' $? "target line: $(echo "$status_out" | sed -n 2p)"

# E7 start brings A back without anyone starting the distro
bash "$cli" -d "$distro" start >/dev/null 2>&1
t=$(wait_for 30 converged "$distro"); [ "$t" -ge 0 ]; check 'E7 wsl-service start -> A back with one holder within 30s' $? "elapsed=${t}s"

echo "# $fails failed"
exit "$fails"
