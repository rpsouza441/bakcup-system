# Phase 6 Pattern Map

## Files and Closest Analogs

| New/modified file | Role | Closest analog | Pattern to preserve |
|-------------------|------|----------------|---------------------|
| `install.sh` | deployment CLI | `bin/backupctl` | explicit subcommands/options, fail closed, print observable status markers |
| `uninstall.sh` | removal CLI | `install.sh` | shared path overrides, dry-run printer, allowlisted mutations |
| `bin/power-cycle` | safety-critical operator command | `bin/backup-run` | `set -uo pipefail`, repo-relative library loading, runtime directory and `flock` |
| `systemd/power-cycle.service` | destructive oneshot | `systemd/backup.service` | root oneshot, explicit timeout, append-only log path, no automatic service enablement |
| `systemd/power-cycle.timer` | opt-in schedule | `systemd/backup.timer` | explicit `Unit=`, `Persistent=false`, `[Install] WantedBy=timers.target` |
| `tests/install.bats` | deployment behavior | `tests/backupctl.bats` | temp roots, command call log, behavior assertions |
| `tests/power-cycle.bats` | command safety | `tests/docker-lifecycle.bats` | hold locks, signal/race safety, stub external host commands |
| `docs/deployment.md` | operator runbook | `README.md` | copy-paste commands plus explicit safety warnings |
| `docs/recovery.md` | rollback/recovery runbook | Phase 2 recovery docs in plans | deterministic steps and observable success checks |

## Reusable Assets

- `bin/backup-run` lock: `${BACKUP_RUNTIME_DIR}/backup.lock`, FD-backed `flock -n`.
- `lib/config.sh`: `config_load` and `config_apply_defaults`, with `/etc/backup-system/backup.conf` outside releases.
- `tests/test_helper/common.bash`: isolated state/log/runtime roots.
- `tests/fixtures/bin-stub/systemctl` and `systemd-analyze`: call-log convention.
- `systemd/backup*.{service,timer}`: current unit naming and operator activation model.

## Landmines

- Never copy test stubs over symlinks to real commands; Phase 5 validation once overwrote `/usr/bin/rsync` through a symlink.
- Do not infer backup activity from a PID file or only from `systemctl`; share the actual flock.
- Do not let installer dry-run call `daemon-reload`, `enable`, `disable`, `start`, `stop`, or write drop-ins.
- Do not delete configuration, runtime history, logs, releases, credentials, or backup artifacts during uninstall.
- Do not allow a repository unit without `[Install]` to remain reachable through a stale V2 enablement symlink; deployment must detect/refuse or explicitly retire it.
