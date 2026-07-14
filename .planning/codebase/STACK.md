---
last_mapped: 2026-07-14
focus: tech
---

# Stack

## Runtime

The project is a Bash-based Linux backup automation system intended to be installed under `/opt/backup-system`.

Primary runtime:

- Bash scripts with `#!/bin/bash`
- systemd oneshot services and timers
- root execution for backup, mount, Docker, and system paths

There is no package manager manifest, build system, test framework, or application dependency lockfile in the repository today.

## Main Technologies

- Bash shell scripts:
  - `backup-orchestrator.sh`
  - `report-generator.sh`
  - `lib/common.sh`
  - `services/*.sh`
  - `services/report/*.sh`
- systemd units:
  - `systemd/backup.service`
  - `systemd/backup-report.service`
  - `systemd/backup-report.timer`
  - `systemd/rclone-onedrive@.service`
  - dedicated `systemd/rclone-onedrive-jpb.service`
  - dedicated `systemd/rclone-onedrive-immich.service`
- External Linux tools used by scripts:
  - `rsync`
  - `tar`
  - `rclone`
  - `docker`
  - `smartctl`
  - `msmtp`
  - `curl`
  - `timeout`
  - `mount`, `mountpoint`, `df`, `du`, `find`, `grep`, `awk`, `sed`
  - `fsck.ext4`

## Configuration

Public example config lives in:

- `config/backup.conf.example`
- `config/report.conf.example`
- `config/msmtprc.example`

Runtime config is expected at install time:

- `/opt/backup-system/config/backup.conf`
- `/opt/backup-system/config/report.conf`
- `/etc/msmtprc`
- `/root/.config/rclone/rclone.conf`

`lib/common.sh` sources `config/backup.conf` and exits immediately if it is missing. Most service scripts source `lib/common.sh`, so missing backup config stops the system before any graceful fallback.

## Data Paths

Current documented paths:

- logs: `/var/log/backup-system`
- backup source: `DATA_SOURCE` from `config/backup.conf`
- backup destination: `DATA_DEST` from `config/backup.conf`
- current rsync snapshot: `$DATA_DEST/Atual`
- OneDrive mount used for backup TARs: `/SERVER-BACKUP`
- report output: `/var/log/backup-system/reports`
- lock file: `/var/run/backup.lock`

V3 target paths from `PLANO_BACKUP_V3.md`:

- run logs: `/var/log/backup-system/runs/<run-id>/`
- module logs: `/var/log/backup-system/runs/<run-id>/modules/<module>.log`
- run state: `/var/lib/backup-system/runs/<run-id>/result.json`
- latest pointer: `/var/lib/backup-system/latest`
- runtime locks/state: `/run/backup-system/`

## Current Retention Defaults

`config/backup.conf.example` currently defaults:

- `TAR_RETENTION_DAYS=7`
- `DAILY_BACKUP_RETENTION=5`
- `LOG_RETENTION_DAYS=60`

`PLANO_BACKUP_V3.md` says the intended v3 policy is:

- TAR local: 4 days
- TAR OneDrive: 4 days
- rsync daily folders: 5 days
- logs: 30 days

This is a concrete config drift between current repo defaults and the v3 target.

## Tooling Gaps

Missing today:

- `shellcheck` configuration
- `shfmt` configuration
- Bats tests
- installer/uninstaller
- dry-run install flow
- structured state writer
- JSON tooling contract
- direct `rclone copyto` upload module
- `rtcwake` power-cycle units
- `flock` lock implementation

