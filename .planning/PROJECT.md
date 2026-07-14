# Backup System V3

## What This Is

Backup System V3 is the next version of this server backup automation project. It evolves the current Bash/systemd backup system from a linear log-driven script into a safer modular runner with structured state, guaranteed Docker recovery, verified local and OneDrive artifacts, integrated reporting, controlled scheduling, and rollback-friendly deployment.

The project is for operating a home/server backup workflow that currently uses rsync snapshots, local TAR archives, OneDrive via rclone, SMART checks, Docker stop/start, and email reports.

## Core Value

The backup run must never leave services in an unsafe state, and every reported backup result must reflect verified local and remote artifacts.

## Requirements

### Validated

- Current system can mount configured physical storages by UUID.
- Current system can collect SMART data with `smartctl`.
- Current system can create rsync snapshots under `DATA_DEST/Atual`.
- Current system can create and locally validate a TAR from the rsync snapshot.
- Current system can send text reports with `msmtp` when configured.

### Active

- [ ] Introduce a V3 runner that records structured per-module state.
- [ ] Guarantee Docker recovery across normal exit, module failure, signal, and systemd stop.
- [ ] Restore only containers that were running before backup started.
- [ ] Keep containers stopped only during the minimum required rsync window.
- [ ] Replace OneDrive mount-copy backup upload with direct `rclone copyto` staging, verification, and promotion.
- [ ] Make reports read structured run state instead of inferring from logs.
- [ ] Move backup scheduling from boot service enablement to configurable `backup.timer`.
- [ ] Add power-cycle support through tested `rtcwake` service/timer.
- [ ] Add tests and verification for failure, timeout, skipped dependencies, and rollback paths.

### Out of Scope

- Restic/Backrest implementation in this flow - planned as a separate future project.
- Per-compose/stack backup isolation in first V3 - keep the initial cold rsync model, then evolve later.
- Power consumption optimization decisions - measure and decide outside this update.
- Replacing damaged disks - urgent operational work, but not solved by code changes.

## Context

The current repository is a v2-style Bash backup system. The main entry point is `backup-orchestrator.sh`, with modules in `services/`, shared helpers in `lib/common.sh`, reporting through `report-generator.sh`, and systemd units under `systemd/`.

The codebase map in `.planning/codebase/` shows the current system has useful building blocks but weak control flow. Key issues include global `set -e`, module `exit`, Docker restore only at the end, `docker start` starting all containers, `cp` to an rclone VFS mount, report status reconstructed from log text, a boot-enabled backup service, and no structured run state.

`PLANO_BACKUP_V3.md` is the source plan for the target architecture and contains closed decisions, test scenarios, rollout guidance, and known hardware risks.

## Constraints

- **Runtime**: Bash and systemd remain the base platform - this is an operational Linux backup system, not an app rewrite.
- **Compatibility**: Existing config examples and install paths should migrate carefully from `/opt/backup-system`.
- **Safety**: Docker recovery must be improved before high-risk cloud or scheduling changes.
- **Data Integrity**: OneDrive success must require direct upload verification, not only local TAR creation.
- **Secrets**: rclone, SMTP, Restic, and cloud credentials must stay outside Git.
- **Operations**: Rollout must support dry-run install, manual validation, and rollback by Git/installed version.
- **Hardware**: Disk SMART warnings from the V3 plan are real operational risk and should influence rollout priority.

## Key Decisions

| Decision | Rationale | Outcome |
|----------|-----------|---------|
| Use horizontal roadmap phases | This is infrastructure work with layered safety dependencies | Pending |
| Keep Restic/Backrest out of V3 backup flow | Avoid coupling two backup systems and schedulers | Pending |
| Prioritize Docker recovery before OneDrive rewrite | Leaving services down is the highest operational risk | Pending |
| Use direct `rclone copyto` for cloud upload | VFS mount copy is not a reliable success boundary | Pending |
| Make report read `result.json` | Log parsing caused misleading status | Pending |
| Use `backup.timer` instead of boot-enabled service | Backup should run at a configured time, not on boot | Pending |

## Evolution

After each phase:

1. Move delivered and verified capabilities from Active to Validated.
2. Add new constraints or decisions discovered during implementation.
3. Keep `What This Is` aligned with the actual installed system.
4. Update roadmap traceability if requirements move between phases.

---
*Last updated: 2026-07-14 after initial brownfield map and V3 planning setup*
