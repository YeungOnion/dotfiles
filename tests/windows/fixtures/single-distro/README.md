# single-distro fixtures

Frozen copies of `decide.ps1`, `wsl-supervisor.ps1` and `register.ps1` as first deployed to a machine
(one supervisor per distro: `-Distro X -StateDir <Dir>\state`, flat `<Dir>\state\desired`, task `WSL keepalive`).
`../migrate.tests.ps1` installs these, then upgrades over them with the current scripts, to prove the upgrade
adopts the running holder and keeps a deliberate `stopped`. Do not edit them: they stand for what is deployed.
