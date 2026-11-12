#!/usr/bin/env fish
# WSL keepalive: chezmoi script 09 (installs the Windows supervisor task), the wsl-service CLI, and the
# decision table. Read-only: it renders templates, runs the CLI against temp state dirs, and runs the pure
# PowerShell decision tests (no distro, no task, no Windows state touched).
# The live behaviour (task, holder, terminate, restart) is tests/windows/live.tests.ps1, a manual tier.
# Run: fishtape tests/fish/wsl_keepalive_test.fish

set -g _repo_root (path resolve (status dirname)/../..)
set -g _src $_repo_root/home
set -g _script $_src/.chezmoiscripts/run_onchange_after_09-wsl-keepalive.sh.tmpl
set -g _ignore $_src/.chezmoiignore
set -g _tdir $_src/.chezmoitemplates/wsl-service
set -g _cli $_src/dot_local/bin/executable_wsl-service
set -g _win_tests $_repo_root/tests/windows

set -g _tmp
set -g _bare_cfg (mktemp --suffix .toml)
set -ga _tmp $_bare_cfg
printf '[data]\n  java_home = ""\n' > $_bare_cfg

function _render --description 'render template $argv[1] with data JSON $argv[2]'
    chezmoi --config $_bare_cfg --source $_src execute-template --override-data $argv[2] < $argv[1]
end

set -g _wsl_k '"chezmoi":{"os":"linux","kernel":{"osrelease":"5.15.167.4-microsoft-standard-WSL2"}}'
set -g _linux_k '"chezmoi":{"os":"linux","kernel":{"osrelease":"7.0.0-38-generic"}}'
set -g _darwin_k '"chezmoi":{"os":"darwin","kernel":{"osrelease":"24.0.0"}}'

@echo "script 09 renders only on a cc host under WSL"

@test "cc host under WSL renders content" \
    (_render $_script "{\"cc_host\":true,$_wsl_k}" | string trim | string length -q; and echo content; or echo empty) = content

@test "WSL without cc_host renders empty" \
    (_render $_script "{\"cc_host\":false,$_wsl_k}" | string trim | string length -q; and echo content; or echo empty) = empty

@test "WSL with cc_host unanswered renders empty" \
    (_render $_script "{$_wsl_k}" | string trim | string length -q; and echo content; or echo empty) = empty

@test "native linux cc host renders empty" \
    (_render $_script "{\"cc_host\":true,$_linux_k}" | string trim | string length -q; and echo content; or echo empty) = empty

@test "darwin cc host renders empty" \
    (_render $_script "{\"cc_host\":true,$_darwin_k}" | string trim | string length -q; and echo content; or echo empty) = empty

@echo "script 09 is a safe, idempotent, retryable chezmoi script"

@test "rendered script passes bash syntax check" \
    (_render $_script "{\"cc_host\":true,$_wsl_k}" | bash -n; echo $status) = 0

for f in wsl-supervisor.ps1 decide.ps1 register.ps1
    @test "the source file $f exists" -f $_tdir/$f
    @test "the script embeds $f's sha256, so editing it re-runs the script" \
        (_render $_script "{\"cc_host\":true,$_wsl_k}" | string match -q "*"(sha256sum < $_tdir/$f | string split ' ')[1]"*"; and echo yes; or echo no) = yes
end

@test "the only 'exit 0' is the no-interop skip: a failure never exits 0 (chezmoi would record it as done)" \
    (_render $_script "{\"cc_host\":true,$_wsl_k}" | string match -r '^\s*exit 0\b' | count) = 1

@test "the script copies a file only when it differs (cmp) and passes -Restart only when a file changed" \
    (set -l r (_render $_script "{\"cc_host\":true,$_wsl_k}"); set -l ok yes; string match -q '*if ! cmp -s*' $r; or set ok no; string match -q '*if [ "$changed" -eq 1 ]; then args+=(-Restart); fi*' $r; or set ok no; echo $ok) = yes

@echo "wsl-service is deployed only on a cc host under WSL"

@test "ignored when cc_host is false" \
    (_render $_ignore "{\"cc_host\":false,$_wsl_k}" | string match -q '.local/bin/wsl-service'; and echo ignored; or echo kept) = ignored

@test "ignored on native linux" \
    (_render $_ignore "{\"cc_host\":true,$_linux_k}" | string match -q '.local/bin/wsl-service'; and echo ignored; or echo kept) = ignored

@test "ignored on darwin" \
    (_render $_ignore "{\"cc_host\":true,$_darwin_k}" | string match -q '.local/bin/wsl-service'; and echo ignored; or echo kept) = ignored

@test "kept on a cc host under WSL" \
    (_render $_ignore "{\"cc_host\":true,$_wsl_k}" | string match -q '.local/bin/wsl-service'; and echo ignored; or echo kept) = kept

@echo "wsl-service CLI"

set -g _sd (mktemp -d)
set -ga _tmp $_sd

function _svc --description 'run the CLI as distro "testd" against state root $_sd; argv = its arguments (stdin closed, stderr merged)'
    env WSL_SERVICE_STATE_DIR=$_sd WSL_DISTRO_NAME=testd bash $_cli $argv </dev/null 2>&1
end
function _svc_code --description 'exit code of the CLI'
    env WSL_SERVICE_STATE_DIR=$_sd WSL_DISTRO_NAME=testd bash $_cli $argv </dev/null >/dev/null 2>&1
    echo $status
end

@test "no heartbeat: status reports silent and exits 1" \
    (_svc_code status) = 1

touch $_sd/last-tick

@test "a distro without a target directory reads as not enrolled and status exits 1" \
    (set -l c (_svc_code status); echo $c-(_svc status | string match -r 'target: +not enrolled' | count)) = 1-1

@test "stop refuses a distro that is not enrolled and creates nothing" \
    (set -l c (_svc_code stop --yes); echo $c-(test -e $_sd/testd; and echo created; or echo none)) = 1-none

@test "start enrolls the distro: <root>/<distro>/target holds running" \
    (_svc start >/dev/null; cat $_sd/testd/target) = running

@test "an enrolled distro with a fresh heartbeat reads as ticking and exits 0" \
    (_svc_code status) = 0

@test "stop without --yes and no terminal refuses and changes nothing" \
    (set -l c (_svc_code stop); echo $c-(cat $_sd/testd/target)) = 1-running

@test "stop --yes writes exactly 'stopped' plus a newline" \
    (_svc stop --yes >/dev/null; od -An -c $_sd/testd/target | string trim | string replace -ra '\s+' ' ') = 's t o p p e d \n'

@test "status then shows target stopped" \
    (_svc status | string match -r 'target: +stopped' | count) = 1

@test "start writes running" \
    (_svc start >/dev/null; cat $_sd/testd/target) = running

@test "unreadable target shows as unknown" \
    (printf garbage > $_sd/testd/target; _svc status | string match -r 'target: +unknown\(garbage\)' | count) = 1

printf 'running\n' > $_sd/testd/target

@test "-d <other> enrolls and stops only that distro, never this one" \
    (_svc -d other start >/dev/null; _svc -d other stop --yes >/dev/null; echo (cat $_sd/other/target)-(cat $_sd/testd/target)) = stopped-running

@test "-d with a bad name exits 2 and creates nothing outside the state root" \
    (set -l a (_svc_code -d ../escape start); set -l b (_svc_code -d 'a b' start); echo $a-$b-(test -e $_sd/../escape; and echo created; or echo none)) = 2-2-none

@test "no distro (outside WSL, no -d) exits 2" \
    (env -u WSL_DISTRO_NAME WSL_SERVICE_STATE_DIR=$_sd bash $_cli status </dev/null >/dev/null 2>&1; echo $status) = 2

touch -d '5 minutes ago' $_sd/last-tick

@test "a stale heartbeat reads as stale and exits 1" \
    (_svc status | string match -q '*stale*'; and echo stale; or echo other) = stale

@test "stop refuses when the supervisor is stale (nothing would carry it out)" \
    (set -l c (_svc_code stop --yes); echo $c-(cat $_sd/testd/target)) = 1-running

@test "no pointer and no override: exit 2 with a pointer to chezmoi apply" \
    (env -u WSL_SERVICE_STATE_DIR WSL_DISTRO_NAME=testd XDG_STATE_HOME=$_sd/none bash $_cli status 2>&1 </dev/null | string match -q '*no supervisor installed*'; and echo yes; or echo no) = yes

@test "unknown command exits 2" \
    (_svc_code frobnicate) = 2

@test "CLI passes bash syntax check" \
    (bash -n $_cli; echo $status) = 0

@echo "decision table (PowerShell, pure)"

set -g _ps /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe
if test -x $_ps; and test -e /proc/sys/fs/binfmt_misc/WSLInterop
    # Interop drops calls now and then (accept4 failed 110): retry before calling it a failure.
    set -g _enc (cat $_tdir/decide.ps1 $_win_tests/decide.tests.ps1 | iconv -f UTF-8 -t UTF-16LE | base64 -w0)
    set -g _decide_out
    for try in 1 2 3
        set -g _decide_out (env -C / timeout 60 $_ps -NoProfile -NonInteractive -EncodedCommand $_enc 2>&1 | string replace -a \r '' | string replace -a \0 '' | string match -r '^\d+ cases, \d+ failed$')
        test -n "$_decide_out"; and break
        sleep 3
    end
    @test "every decision case passes (a failed probe never acts)" (string match -rq '^\d+ cases, 0 failed$' -- "$_decide_out"; echo $status) = 0
else
    @echo "skip: no powershell.exe interop here, decision table not run"
end

trash $_tmp
