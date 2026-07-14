---
last_mapped: 2026-07-14
focus: concerns
---

# Concerns

## Highest-Risk Current Behaviors

1. Docker restore is not guaranteed.

   `backup-orchestrator.sh` starts Docker only in phase 8. If systemd kills the service, the shell exits early, or the host receives a signal before phase 8, restore may not run.

2. Docker start changes pre-existing state.

   `services/docker-control.sh` starts `docker ps -a -q`, so containers that were intentionally stopped before backup can be started by the backup flow.

3. `set -e` and module `exit` make the flow brittle.

   Scripts such as `backup-orchestrator.sh`, `services/rsync-backup.sh`, `services/tar-backup.sh`, `services/storage-mounts.sh`, and `report-generator.sh` use `set -e`.

4. OneDrive backup success depends on rclone mount VFS semantics.

   `services/tar-backup.sh` uses `cp` into `/SERVER-BACKUP`. The v3 plan correctly identifies this as unsafe for a backup success signal because mount write/cache behavior can differ from direct remote completion.

5. Report can misrepresent backup state.

   `report-generator.sh` infers state from logs. `services/report/analyze-backup.sh` can mark TAR local success separately from cloud integrity, and the v3 plan notes historical cases where local TAR success masked upload failure.

6. Backup service runs on boot.

   `systemd/backup.service` is installed with `WantedBy=multi-user.target`, and README instructs `systemctl enable backup.service`. V3 wants timer-only execution.

7. Timeout is too small for current work.

   `systemd/backup.service` has `TimeoutStartSec=7200`. V3 says this has killed runs after two hours.

8. Lock is PID-file based.

   `lib/common.sh` uses `/var/run/backup.lock`, not `flock`. Stale PID handling exists but is less robust than kernel locks.

9. rsync log handling is noisy and error detection is fragile.

   `services/rsync-backup.sh` uses `--progress` and warns on `grep -qi "error|failed"`, which can match file names.

10. Cleanup can remove without structured validation.

    `services/cleanup.sh` removes old local and remote TARs by age/name. It does not consult a manifest of validated backups and does not protect the last valid remote backup.

## Security Concerns

- Shell-sourced config can execute arbitrary code if config file is compromised.
- rclone config and SMTP secrets are intentionally outside repo, but docs should emphasize permissions.
- Reports may include paths and logs; V3 should redact URLs with tokens and avoid leaking authenticated OneDrive details.
- `fsck.ext4 -y` runs automatically in `lib/common.sh` during mount, which is operationally aggressive and should be explicitly reviewed for unattended use.

## Operational Concerns

- `report-generator.sh` has `set -e` and can stop before sending email.
- Disk and mount queries in report modules lack timeouts in some places.
- `backup-report.timer` has `Persistent=true`, so it can run after boot independently of whether a backup finished.
- There is no install dry-run, version marker, or rollback mechanism in repo.

## Hardware Context From V3 Plan

`PLANO_BACKUP_V3.md` documents serious disk concerns:

- storage1: pending sectors, offline uncorrectable sectors, ATA errors
- storage0: pending sectors and CRC errors
- storage3: old disk, reported errors and CRC

These are outside code behavior but should affect rollout priority. V3 should not be treated as a substitute for hardware remediation.

## Practical Risk Order

The first implementation work should reduce the chance of leaving Docker down:

1. capture originally running containers
2. idempotent Docker recovery helper
3. trap and `ExecStopPost`
4. runner/finalizer model
5. direct rclone upload and structured report

