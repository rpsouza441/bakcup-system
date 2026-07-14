---
last_mapped: 2026-07-14
focus: quality
---

# Testing

## Current Test Coverage

No test directory exists today.

No detected project test framework:

- no `tests/`
- no Bats tests
- no shellcheck config
- no shfmt config
- no CI workflow

The README documents manual operational commands, but not repeatable verification.

## Current Manual Verification Points

The system can currently be manually checked through:

- `sudo /opt/backup-system/backup-orchestrator.sh`
- `sudo /opt/backup-system/report-generator.sh`
- `systemctl status backup-report.timer`
- `systemctl status rclone-onedrive@SERVER-BACKUP.service`
- `journalctl -u backup.service -n 50`
- `rclone lsd onedrive:SERVER-BACKUP`
- `msmtp` test email command

## V3 Required Test Matrix

`PLANO_BACKUP_V3.md` defines a useful minimum test matrix:

- storage2 absent
- OneDrive unavailable
- rsync failure
- TAR failure
- upload timeout
- `SIGTERM` during rsync
- one container fails to start
- container was already stopped before backup
- email failure
- invalid clock
- concurrent execution
- remote partial file
- storage almost full

## Recommended Test Layers

Unit tests with Bats:

- state JSON creation and status transitions
- runner dependency handling
- aggregate status calculation
- Docker capture/restore list behavior using command stubs
- rclone upload promote/verify logic using command stubs
- retention selection logic
- config validation

Integration tests:

- fake module succeeds/fails/skips and finalizer still runs
- `SIGTERM` triggers restore handler
- lock prevents concurrent run
- report reads `result.json`, not logs
- archive validate failure prevents OneDrive upload

Static checks:

- `shellcheck`
- `shfmt --diff`
- `systemd-analyze verify systemd/*.service systemd/*.timer`

Operational validation:

- dry-run install
- manual backup in controlled mode
- seven successful wake/backup/email cycles before removing fallback BIOS/cron behavior

## Testability Gaps in Current Code

Current scripts are hard to test because:

- modules source real config directly
- modules execute real system commands inline
- many scripts call `exit`
- global paths are hardcoded
- state is in logs instead of structured files
- Docker and rclone actions are not abstracted behind testable helpers

V3 should make commands injectable where possible, at least for tests.

