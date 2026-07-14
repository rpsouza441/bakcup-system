---
last_mapped: 2026-07-14
focus: arch
---

# Structure

## Current Repository Layout

```text
.
|-- backup-orchestrator.sh
|-- report-generator.sh
|-- README.md
|-- PLANO_BACKUP_V3.md
|-- config/
|   |-- backup.conf.example
|   |-- report.conf.example
|   `-- msmtprc.example
|-- lib/
|   `-- common.sh
|-- services/
|   |-- cleanup.sh
|   |-- docker-control.sh
|   |-- rsync-backup.sh
|   |-- smart-check.sh
|   |-- storage-mounts.sh
|   |-- tar-backup.sh
|   `-- report/
|       |-- analyze-backup.sh
|       |-- analyze-disk.sh
|       |-- analyze-rsync.sh
|       |-- analyze-smart.sh
|       `-- send-email.sh
`-- systemd/
    |-- backup.service
    |-- backup-report.service
    |-- backup-report.timer
    |-- rclone-onedrive@.service
    |-- rclone-onedrive-jpb.service
    `-- rclone-onedrive-immich.service
```

## Current Naming

Current names are service-oriented:

- `backup-orchestrator.sh`
- `services/*-backup.sh`
- `services/*-check.sh`
- `services/*-control.sh`

Report modules use analyzer naming:

- `analyze-backup.sh`
- `analyze-smart.sh`
- `analyze-rsync.sh`
- `analyze-disk.sh`

## V3 Proposed Layout

`PLANO_BACKUP_V3.md` proposes a larger installable structure:

```text
backup-system/
|-- README.md
|-- CHANGELOG.md
|-- install.sh
|-- uninstall.sh
|-- bin/
|   |-- backup-run
|   |-- backup-module
|   |-- docker-recover
|   `-- power-cycle
|-- lib/
|   |-- common.sh
|   |-- state.sh
|   |-- logging.sh
|   `-- notify.sh
|-- modules/
|   |-- preflight.sh
|   |-- storage.sh
|   |-- smart.sh
|   |-- cleanup-pre.sh
|   |-- docker-stop.sh
|   |-- rsync.sh
|   |-- docker-start.sh
|   |-- archive.sh
|   |-- onedrive.sh
|   |-- retention.sh
|   `-- email.sh
|-- config/
|   |-- backup.conf.example
|   |-- excludes.example
|   `-- retention.conf.example
|-- systemd/
|   |-- backup.service
|   |-- backup.timer
|   |-- backup-watchdog.service
|   |-- backup-watchdog.timer
|   |-- power-cycle.service
|   `-- power-cycle.timer
|-- tests/
|   |-- unit/
|   |-- integration/
|   `-- fixtures/
`-- docs/
    |-- architecture.md
    |-- recovery.md
    |-- restore-tests.md
    `-- deployment.md
```

## Suggested Migration Structure

Do not rename everything in one uncontrolled change. The practical migration can be staged:

1. Add `lib/state.sh`, `lib/logging.sh`, and `lib/runner.sh` while keeping existing service scripts.
2. Add `bin/backup-run` as the new entry point.
3. Wrap existing scripts as modules or port one at a time into `modules/`.
4. Add `bin/docker-recover` early, because it reduces operational risk.
5. Introduce new systemd units after the new entry point works manually.
6. Retire `backup-orchestrator.sh` and `report-generator.sh` only after the new flow sends validated reports.

## Files Most Likely to Change First

- `backup-orchestrator.sh` or replacement `bin/backup-run`
- `lib/common.sh`
- new `lib/state.sh`
- new `lib/logging.sh`
- new `lib/runner.sh`
- `services/docker-control.sh` or new `modules/docker-stop.sh` and `bin/docker-recover`
- `systemd/backup.service`
- new `systemd/backup.timer`

## Files That Can Be Reused

- SMART parsing from `services/smart-check.sh`
- msmtp send logic from `services/report/send-email.sh`
- disk usage checks from `services/report/analyze-disk.sh`, after adding timeouts
- storage UUID mount helpers from `lib/common.sh`, after removing hard exits
- rsync command shape from `services/rsync-backup.sh`, after removing `--progress` and text false-positive checks

