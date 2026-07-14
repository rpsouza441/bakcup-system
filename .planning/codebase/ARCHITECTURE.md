---
last_mapped: 2026-07-14
focus: arch
---

# Architecture

## Current Shape

The current system is a linear Bash orchestrator with modular service scripts.

Entry points:

- backup: `backup-orchestrator.sh`
- report: `report-generator.sh`
- systemd backup unit: `systemd/backup.service`
- systemd report timer: `systemd/backup-report.timer`

Shared library:

- `lib/common.sh`

Service modules:

- `services/storage-mounts.sh`
- `services/smart-check.sh`
- `services/docker-control.sh`
- `services/rsync-backup.sh`
- `services/tar-backup.sh`
- `services/cleanup.sh`

Report modules:

- `services/report/analyze-backup.sh`
- `services/report/analyze-smart.sh`
- `services/report/analyze-rsync.sh`
- `services/report/analyze-disk.sh`
- `services/report/send-email.sh`

## Current Backup Flow

`backup-orchestrator.sh` currently executes:

1. sleep 30 seconds for boot/device readiness
2. acquire PID-file lock
3. mount physical storages
4. run SMART check
5. verify OneDrive mounts
6. stop Docker containers
7. run rsync backup
8. create TAR and copy to OneDrive mount
9. cleanup old artifacts
10. start Docker containers
11. write text summary
12. exit 0 if no counted critical errors, otherwise 1

The flow is linear, not a dependency graph. Some services are called with `allow_failure=true`, but modules themselves still use `set -e` and `exit`.

## Current State Model

There is no durable structured run state.

Current state signals are spread across:

- main backup log: `/var/log/backup-system/backup_*.log`
- rsync log: `/var/log/backup-system/rsync_*.log`
- SMART log: `/var/log/backup-system/smart_*.log`
- symlink: `/var/log/backup-system/smart_latest.log`
- PID lock: `/var/run/backup.lock`
- report text: `/var/log/backup-system/reports/backup_report_YYYYMMDD.txt`

`report-generator.sh` reconstructs state by finding today's logs and parsing text patterns.

## Error Model

Current error handling is mixed:

- `backup-orchestrator.sh` uses `set -e`
- service scripts use `set -e`
- service scripts call `exit 1` on failures
- orchestrator `run_service` can convert a service failure into counted warning if `allow_failure=true`
- Docker start is just a late normal phase, not a guaranteed finalizer
- report generation is outside the backup run, so it cannot reliably report partial state during failure

This makes the system vulnerable to early exits and incomplete cleanup/restoration.

## V3 Target Architecture

`PLANO_BACKUP_V3.md` defines a runner/finalizer architecture:

- no global `set -e` as flow controller
- modules return code, status, summary, log file, and artifacts
- dependencies convert missing prerequisites into `SKIPPED`
- independent modules continue after failures
- Docker recovery and email always run
- final aggregate status is returned only after all required finalizers

Target statuses:

- `PENDING`
- `RUNNING`
- `SUCCESS`
- `WARNING`
- `FAILED`
- `SKIPPED`

Target module flow:

1. preflight
2. physical mounts
3. SMART
4. space and preventive cleanup
5. capture active containers
6. stop only captured containers
7. rsync local consistent snapshot
8. restore Docker immediately
9. archive snapshot
10. validate local archive
11. upload through direct rclone
12. verify remote object
13. retention
14. report/email
15. metrics/final aggregate status

## Primary Architectural Gap

The current code is a script chain. V3 needs a small orchestration framework:

- `bin/backup-run` as the stable entry point
- `lib/state.sh` for JSON state
- `lib/logging.sh` for run/module logs
- `lib/runner.sh` or equivalent for module execution and dependency handling
- idempotent `bin/docker-recover`
- modules under `modules/` instead of service scripts that own process exit

