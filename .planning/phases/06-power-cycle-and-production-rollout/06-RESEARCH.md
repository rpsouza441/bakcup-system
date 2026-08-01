---
phase: 06
slug: power-cycle-and-production-rollout
status: complete
researched: 2026-08-01
---

# Phase 6 Research: Power Cycle and Production Rollout

## Research Summary

Phase 6 should use a versioned installation rooted at `/opt/backup-system`, keep runtime configuration in `/etc/backup-system`, and make the active release an atomic `current` symlink. systemd units must point at `/opt/backup-system/current/...`; this makes the installed commit observable and rollback a symlink change rather than an in-place overwrite.

The power-cycle guard must use the same `flock` lock as `bin/backup-run`. Checking only `systemctl is-active` has a race between the check and shutdown. Acquiring the lock non-blockingly and holding it until `rtcwake` starts makes backup and shutdown mutually exclusive. A pending Docker capture file is a second refusal condition because it represents an interrupted recovery path.

`rtcwake` supports `show`, `no`, `off`, and `--dry-run`. `off` invokes shutdown and is hardware-dependent; upstream explicitly notes that S5 wake is not officially supported by ACPI and may not work on every machine. Therefore the implementation must expose safe inspection/dry-run/alarm-only commands and require an explicit destructive command for poweroff. Sources: [rtcwake(8)](https://man7.org/linux/man-pages/man8/rtcwake.8.html), [systemd-inhibit](https://www.freedesktop.org/software/systemd/man/250/systemd-inhibit.html), and [systemd shutdown logic](https://www.freedesktop.org/software/systemd/man/254/systemd-halt.service.html).

## Recommended Architecture

### Versioned release layout

```
/opt/backup-system/
  current -> releases/<release-id>
  releases/<release-id>/
    VERSION
    bin/
    lib/
    modules/
    systemd/
    README.md
/etc/backup-system/
  backup.conf
  report.conf
/var/lib/backup-system/
/var/log/backup-system/
/run/backup-system/
```

- Release ID: sanitized `git rev-parse --short=12 HEAD`, with a deterministic `source-<hash>` fallback when Git metadata is unavailable.
- `VERSION` records full commit, release ID, and installation timestamp.
- `install.sh --dry-run` prints every intended mutation and performs only read-only validation plus temporary-file checks.
- Normal install copies to a new release, validates installed units, atomically switches `current`, installs unit files, and runs `daemon-reload`; it does not enable or start timers.
- If legacy `backup.service` is enabled, installation refuses unless the operator explicitly passes the V2-retirement flag. The flag is implemented now but must not be used against production without the agreed cutover conversation.
- Runtime configuration is created from examples only when missing and is never overwritten.
- Rollback validates the target release and its unit set before switching `current`.
- Uninstall disables/removes only V3 unit files and `current`; releases, configuration, credentials, logs, state, and backup artifacts remain.

### Power-cycle command

Recommended subcommands:

- `power-cycle check`: validate root, `rtcwake`, supported modes, RTC visibility, configuration, lock availability, and pending Docker state without setting an alarm.
- `power-cycle test --seconds N`: acquire/hold the backup lock and run `rtcwake -m no -s N`; never shuts down.
- `power-cycle show`: run `rtcwake -m show`.
- `power-cycle run`: acquire/hold the backup lock, reject pending Docker recovery, validate configured seconds, `sync`, then execute `rtcwake -m off -s N`.
- `--dry-run`: print the final `rtcwake` operation without setting an alarm or shutting down.

The service invokes `power-cycle run`; the timer remains disabled after installation. The timer's repository default may be 01:00 with `Persistent=false`, while wake duration defaults to 18,000 seconds. Both values must be operator-visible and documented.

### Shutdown safety

- The power-cycle process opens `${BACKUP_RUNTIME_DIR:-/run/backup-system}/backup.lock` on the same FD contract used by `backup-run` and uses `flock -n`.
- Failure to acquire returns a dedicated non-zero code and never calls `sync` or `rtcwake`.
- Presence of a non-empty `/run/backup-system/docker-running.list` refuses shutdown even if the backup process died and released its lock.
- Wake seconds must be an integer inside a conservative configurable range; tests must cover empty, non-numeric, too-small, and too-large values.
- `rtcwake -m off` must be reached only by the `run` subcommand, never by `check`, `show`, `test`, or `--dry-run`.
- Test stubs log invocations and fail closed when an unexpected command reaches the real PATH.

## Security Threat Model

| ID | Threat | Severity | Mitigation |
|----|--------|----------|------------|
| T-06-01 | Installer overwrites configuration or credentials | High | Never overwrite existing `/etc/backup-system/*.conf`; examples only seed missing files; tests assert byte-for-byte preservation. |
| T-06-02 | Installer enables a timer or replaces enabled V2 unexpectedly | High | No implicit enable/start; refuse an enabled legacy service without explicit retirement flag; dry-run reports the condition. |
| T-06-03 | Release ID/path injection escapes the installation root | High | Sanitize release IDs to a strict character set, reject slashes and traversal, resolve target beneath the configured install root. |
| T-06-04 | Power-cycle races with a starting/running backup | Critical | Share and hold the same `flock` lock from guard through `rtcwake`; verify tests with a held lock. |
| T-06-05 | Shutdown occurs with pending Docker recovery | Critical | Refuse when durable runtime capture state is non-empty; never auto-recover as a side effect of power-cycle. |
| T-06-06 | A test invokes real `rtcwake -m off` or host `systemctl` | Critical | PATH-first command stubs, environment-overridable roots, explicit call logs, and a test that fails if the real binary path is used. |
| T-06-07 | Rollback switches to a corrupt/incomplete release | High | Validate required executables and systemd units before changing `current`; switch symlink atomically. |
| T-06-08 | Uninstall destroys backups, state, logs, or secrets | Critical | Remove only an allowlisted set of V3 units and the active symlink; preserve `/etc`, `/var/lib`, `/var/log`, release history, and data paths. |

## Validation Architecture

### Automated tests

- `tests/install.bats`: dry-run purity, version manifest, executable modes, config preservation, no implicit activation, enabled-V2 refusal, rollback validation, uninstall allowlist.
- `tests/power-cycle.bats`: safe commands, lock contention, pending Docker state, seconds validation, dry-run, exact `rtcwake` modes, and `sync` ordering.
- `tests/systemd-units.bats`: source assertions for unit paths, disabled-by-default timer, and service guard behavior.
- Existing full Bats suite protects Phases 1-5.
- `bash -n` and ShellCheck cover every V3 shell file.

### Real disposable-VPS checks

- `systemd-analyze verify` for every installed V3 unit.
- `install.sh --dry-run` leaves `/opt`, `/etc`, and `/etc/systemd/system` unchanged.
- Install into a disposable root or host, confirm file modes, `VERSION`, `current`, and disabled timers.
- Exercise rollback between two disposable releases.
- Run `power-cycle check`, `show`, and `test --seconds 300` first.
- Run a real `off`/wake test only after user supplies VPS access and explicitly approves the destructive window.

### Production-only evidence (deferred)

- Real server cutover, V2 retirement, credentials, disks, OneDrive, SMTP, and seven consecutive cycles remain outside the current autonomous implementation run.

## Planning Guidance

Plan 06-01 should build versioned installation, rollback, and uninstall with tests. Plan 06-02 should build the power-cycle guard and units, update all unit paths, add operator docs and real-host verification, then run the full suite. Plan 06-02 depends on 06-01 because installation must include the final power-cycle units and the path convention must be stable first.
