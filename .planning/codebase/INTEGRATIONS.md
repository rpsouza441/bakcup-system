---
last_mapped: 2026-07-14
focus: tech
---

# Integrations

## systemd

The current system is installed and scheduled through systemd units.

Current units:

- `systemd/backup.service`
  - `Type=oneshot`
  - `ExecStart=/opt/backup-system/backup-orchestrator.sh`
  - `TimeoutStartSec=7200`
  - installed with `WantedBy=multi-user.target`, so README instructs enabling it as a boot service
  - requires `rclone-onedrive@SERVER-BACKUP.service`
- `systemd/backup-report.service`
  - runs `/opt/backup-system/report-generator.sh`
  - `TimeoutStartSec=300`
- `systemd/backup-report.timer`
  - `OnCalendar=*-*-* 09:00:00`
  - `Persistent=true`
  - sends report independently from the backup run
- `systemd/rclone-onedrive@.service`
  - mounts `onedrive:%i` at `/%i`
  - uses `--vfs-cache-mode writes`

V3 target:

- backup should be triggered by `backup.timer`, not boot enablement
- `backup.service` should have `ExecStopPost=` for Docker recovery
- backup timer should use configurable `OnCalendar`, default `06:30`
- `Persistent=false` is intentional so missed schedule does not run immediately at boot
- report timer should be disabled after report becomes part of backup finalization
- power-cycle should use dedicated service/timer, not cron

## Docker

Current integration:

- `services/docker-control.sh stop` runs `docker ps -q` and stops every running container.
- `services/docker-control.sh start` runs `docker ps -a -q` and starts every container, including containers that were intentionally stopped before backup.
- Docker restore only happens in the normal phase 8 of `backup-orchestrator.sh`.

V3 target:

- capture originally running containers before stop
- restore only that captured set
- run restore immediately after rsync
- make restore idempotent
- protect restore with normal finalizer, shell trap, and `ExecStopPost=`

## OneDrive / rclone

Current integration:

- `/SERVER-BACKUP` is a mounted rclone VFS path.
- `backup-orchestrator.sh` checks the systemd mount service and `record_mountcheck`.
- `services/tar-backup.sh` creates a local tarball and copies it with `cp` to `/SERVER-BACKUP`.
- It validates local and remote sizes through filesystem `stat`.

V3 target:

- do not rely on mount VFS for backup upload
- upload directly with `rclone copyto`
- stage under `onedrive:SERVER-BACKUP/.partial/`
- validate exit code and size/hash where available
- promote to final remote name only after validation
- cleanup must avoid deleting the last valid remote backup

## SMART

Current integration:

- `services/smart-check.sh` uses `smartctl --scan`, `smartctl -H`, `smartctl -A`, and `smartctl -x`.
- It writes `/var/log/backup-system/smart_<timestamp>.log`.
- It updates `/var/log/backup-system/smart_latest.log`.
- `services/report/analyze-smart.sh` parses the text log.

V3 target:

- SMART should be a module with structured status in `result.json`
- report should read structured output rather than scrape logs
- disk serial/UUID and warnings should appear in daily email

## Email / Notification

Current integration:

- `report-generator.sh` builds a text report from logs.
- `services/report/send-email.sh` sends with `msmtp`.
- webhook fallback uses `curl`.
- report delivery is scheduled separately by `backup-report.timer`.

V3 target:

- email module runs inside the backup flow
- email is finalizer-like and runs for success, warnings, failures, and skipped modules
- SMTP failure should spool locally for retry
- separate report timer should be disabled to prevent duplicates

## Storage / Filesystem

Current integration:

- `services/storage-mounts.sh` iterates `STORAGES` from config.
- `lib/common.sh` mounts by UUID, runs `fsck.ext4 -y`, and creates mount points.
- `services/rsync-backup.sh` checks that `dirname "$DATA_DEST"` is mounted.

V3 target:

- storage checks become structured modules with `SUCCESS`, `WARNING`, `FAILED`, or `SKIPPED`
- dependency failure should skip dependent modules instead of terminating unrelated finalization
- preflight should validate time/NTP before generating date-sensitive artifact names

