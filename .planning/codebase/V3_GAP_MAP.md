---
last_mapped: 2026-07-14
source_plan: PLANO_BACKUP_V3.md
---

# V3 Gap Map

## Current System Summary

The repository currently contains a v2-style modular Bash backup system:

- linear orchestrator: `backup-orchestrator.sh`
- shared shell helpers: `lib/common.sh`
- service modules under `services/`
- separate report generator: `report-generator.sh`
- report analyzers under `services/report/`
- systemd backup service enabled like a boot service
- separate report service/timer
- rclone OneDrive mounts managed by systemd

The system already has useful building blocks: storage mount logic, SMART scan logic, rsync snapshot logic, TAR creation, cleanup, report text generation, and msmtp delivery.

The main problem is not missing features. The main problem is control flow: failure handling, state, Docker recovery, and cloud verification are not reliable enough for the v3 target.

## Today to V3 Map

### Orchestration

Today:

- `backup-orchestrator.sh` runs a fixed linear sequence.
- Uses `set -e`.
- Counts some failures in `BACKUP_ERRORS`.
- Docker start and summary happen only if execution reaches those phases.

V3:

- runner executes modules with explicit status.
- module failure does not abort unrelated work.
- dependencies become `SKIPPED`.
- Docker recovery and email are finalizers.
- aggregate exit code is decided at the end.

Migration:

1. add state/logging/runner libraries
2. create `bin/backup-run`
3. port modules one at a time
4. keep old orchestrator until new flow passes controlled backup

### State

Today:

- logs are the source of truth.
- report reconstructs state by grepping current-day logs.
- no run ID, no durable JSON, no module artifact list.

V3:

- `/var/lib/backup-system/runs/<run-id>/result.json`
- module fields: name, status, times, duration, exit_code, summary, log_file, artifacts
- report reads JSON.

Migration:

1. implement `lib/state.sh`
2. write result JSON for a fake run
3. update runner to write module states
4. update report to prefer JSON, then retire log inference

### Docker

Today:

- stop all currently running containers.
- start all containers, including previously stopped ones.
- no trap recovery.
- no `ExecStopPost`.

V3:

- capture originally running containers.
- stop only captured set.
- restore only captured set.
- restore immediately after rsync.
- restore through normal finalizer, trap, and systemd `ExecStopPost`.

Migration:

1. add `bin/docker-recover`
2. write `/run/backup-system/docker-running.list`
3. adjust stop/start logic to use captured list
4. add trap in new entry point
5. update `systemd/backup.service`

### Rsync

Today:

- `services/rsync-backup.sh` checks destination mount and disk space.
- uses `--progress`
- stores daily backup dir by day number
- detects possible errors by grepping `error|failed`
- exits directly on failure

V3:

- rsync is a module with real exit code captured.
- no `--progress` in non-interactive service.
- report uses structured rsync result.
- Docker comes back immediately after rsync.

Migration:

1. remove `--progress`
2. capture rsync exit code and stats into state
3. stop treating filename text as failure
4. make archive depend on rsync `SUCCESS`

### Archive and OneDrive

Today:

- `services/tar-backup.sh` creates local `backup_YYYYMMDD_HHMMSS.tar.gz`
- validates TAR locally
- copies with `cp` to `/SERVER-BACKUP`
- compares local and remote filesystem sizes

V3:

- archive happens after Docker is restored
- local SHA-256 is recorded
- direct `rclone copyto` to `.partial`
- remote size/hash verified
- remote object promoted only after validation
- partials cleaned separately

Migration:

1. split `archive.sh` from `onedrive.sh`
2. create local manifest
3. implement `rclone copyto` staging
4. implement verify/promote
5. update retention to consult validated artifacts

### Scheduling

Today:

- README enables `backup.service` directly.
- `systemd/backup.service` has `WantedBy=multi-user.target`.
- report has separate 09:00 persistent timer.

V3:

- backup uses `backup.timer`, default 06:30.
- `Persistent=false`.
- schedule comes from config/drop-in.
- report timer is disabled after email becomes integrated.

Migration:

1. add `systemd/backup.timer`
2. change install docs to disable boot service
3. add config-applied schedule drop-in later
4. disable `backup-report.timer` after integrated report works

### Power Cycle

Today:

- no repo support for `rtcwake`.
- v3 plan says shutdown currently lives in cron outside this repo.

V3:

- timer at 01:00 calls `/usr/sbin/rtcwake -m off -s 18000`
- test `rtcwake` first with no shutdown and 5-minute wake
- keep BIOS fallback until proven.

Migration:

1. document manual test
2. add `bin/power-cycle`
3. add systemd service/timer
4. only remove cron after seven successful cycles

### Reporting

Today:

- separate `report-generator.sh`
- separate `backup-report.timer`
- report reads logs and status patterns
- email failure only prints failure

V3:

- report/email is part of backup flow
- runs for success/warning/failure/skipped
- reads `result.json`
- SMTP failure spools for retry

Migration:

1. make report read `result.json`
2. keep text output initially
3. make email module a finalizer
4. add spool/retry timer
5. disable old report timer

## Suggested GSD Roadmap From This Map

### Phase 1: Foundation Runner and State

Goal: create the v3 execution skeleton without changing backup behavior yet.

Deliver:

- run ID creation
- `result.json`
- per-module log directories
- `flock` lock
- runner with statuses and dependencies
- fake/test modules

### Phase 2: Docker Safety

Goal: make container recovery robust before changing cloud behavior.

Deliver:

- capture originally running containers
- idempotent `docker-recover`
- trap recovery
- `ExecStopPost`
- tests for stopped containers staying stopped

### Phase 3: Local Backup Flow

Goal: port storage, SMART, cleanup-pre, and rsync into the runner.

Deliver:

- storage module
- SMART module
- space/pre-clean module
- rsync module
- Docker restored immediately after rsync

### Phase 4: Archive and OneDrive Verification

Goal: make local archive and remote backup independently verifiable.

Deliver:

- archive module
- SHA-256 manifest
- direct `rclone copyto` upload
- `.partial` staging
- remote verify/promote
- retention of only validated artifacts

### Phase 5: Integrated Reporting and Scheduling

Goal: make daily output truthful and schedule independent from boot.

Deliver:

- report from `result.json`
- email finalizer
- spool/retry for email failure
- `backup.timer`
- old report timer disabled in install path

### Phase 6: Power Cycle and Production Rollout

Goal: add wake/shutdown workflow and deploy with rollback.

Deliver:

- `rtcwake` test workflow
- power-cycle service/timer
- install dry-run
- rollback docs
- seven-day validation checklist

## Immediate Recommendation

Use this map as the brownfield context, then initialize GSD from `PLANO_BACKUP_V3.md` with the roadmap above. The first real code change should be Docker recovery, not OneDrive upload, because the highest operational risk is leaving containers down after timeout or signal.

