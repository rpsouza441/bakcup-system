# Roadmap: Backup System V3

**Created:** 2026-07-14
**Mode:** horizontal layers
**Source context:** `PLANO_BACKUP_V3.md`, `.planning/codebase/`

## Phase Overview

| Phase | Name | Goal | Requirements |
|-------|------|------|--------------|
| 1 | Foundation Runner and State | Establish V3 execution skeleton without changing production backup behavior | RUN-01..RUN-05, TEST-01 |
| 2 | Docker Safety | Guarantee container recovery before broader behavior changes | DOCK-01..DOCK-06, TEST-02 |
| 3 | Local Backup Flow | Port preflight, storage, SMART, cleanup-pre, and rsync into the runner | LOCAL-01..LOCAL-05 |
| 4 | Archive and OneDrive Verification | Make local and remote artifacts independently verifiable | ARC-01..ARC-02, OD-01..OD-04, TEST-03 |
| 5 | Integrated Reporting and Scheduling | Make daily status truthful and schedule independent from boot | REP-01..REP-03, SCH-01..SCH-03, TEST-04 |
| 6 | Power Cycle and Production Rollout | Add wake/shutdown workflow, install dry-run, rollback, and production validation | PWR-01..PWR-02, DEP-01..DEP-03, TEST-05 |

## Phase Details

### Phase 1: Foundation Runner and State

**Goal:** Establish the V3 execution skeleton without changing production backup behavior.

**Requirements:** RUN-01, RUN-02, RUN-03, RUN-04, RUN-05, TEST-01

**Success Criteria:**
1. A stable V3 entry point can create a run ID, run directory, module log directory, and `result.json`.
2. A runner can mark modules as `SUCCESS`, `WARNING`, `FAILED`, or `SKIPPED`.
3. Dependency handling is demonstrated with fake/test modules.
4. `flock` rejects concurrent runs.
5. Tests verify failure does not prevent finalizers.

**Primary files expected:**
- `bin/backup-run`
- `lib/state.sh`
- `lib/logging.sh`
- `lib/runner.sh`
- `tests/`

### Phase 2: Docker Safety

**Goal:** Guarantee container recovery before broader behavior changes.

**Requirements:** DOCK-01, DOCK-02, DOCK-03, DOCK-04, DOCK-05, DOCK-06, TEST-02

**Success Criteria:**
1. Backup captures only initially running containers.
2. Stop/start logic preserves initially stopped containers.
3. `bin/docker-recover` is idempotent and safe when no pending state exists.
4. Trap recovery works for interrupted runs.
5. `systemd/backup.service` includes `ExecStopPost` recovery.

**Primary files expected:**
- `bin/docker-recover`
- `modules/docker-stop.sh`
- `modules/docker-start.sh`
- `systemd/backup.service`
- Docker recovery tests

### Phase 3: Local Backup Flow

**Goal:** Port preflight, storage, SMART, cleanup-pre, and rsync into the runner.

**Requirements:** LOCAL-01, LOCAL-02, LOCAL-03, LOCAL-04, LOCAL-05

**Success Criteria:**
1. Preflight validates required tools, config, paths, and plausible time.
2. Storage and SMART modules write structured results.
3. Rsync runs without `--progress` and records exit code/stats.
4. Docker is restored immediately after rsync.
5. Archive/cloud modules are skipped when rsync fails.

**Primary files expected:**
- `modules/preflight.sh`
- `modules/storage.sh`
- `modules/smart.sh`
- `modules/cleanup-pre.sh`
- `modules/rsync.sh`

### Phase 4: Archive and OneDrive Verification

**Goal:** Make local and remote artifacts independently verifiable.

**Requirements:** ARC-01, ARC-02, OD-01, OD-02, OD-03, OD-04, TEST-03

**Success Criteria:**
1. Archive runs after Docker restore.
2. Local TAR validation records size and SHA-256.
3. OneDrive upload uses `rclone copyto` to `.partial`.
4. Remote verification passes before promotion to final name.
5. Retention protects the last valid remote backup.

**Primary files expected:**
- `modules/archive.sh`
- `modules/onedrive.sh`
- `modules/retention.sh`
- manifest format documentation
- rclone upload tests

### Phase 5: Integrated Reporting and Scheduling

**Goal:** Make daily status truthful and schedule independent from boot.

**Requirements:** REP-01, REP-02, REP-03, SCH-01, SCH-02, SCH-03, TEST-04

**Success Criteria:**
1. Report reads `result.json` and no longer relies on grepping daily logs.
2. Email runs for success, warning, failure, and skipped modules.
3. SMTP failure writes a retryable spool entry.
4. `backup.timer` replaces boot-enabled backup execution.
5. Old `backup-report.timer` is disabled in the install path after integrated reporting works.

**Primary files expected:**
- `modules/email.sh`
- `lib/notify.sh`
- `systemd/backup.timer`
- email retry service/timer if needed
- updated README/install docs

### Phase 6: Power Cycle and Production Rollout

**Goal:** Add wake/shutdown workflow, install dry-run, rollback, and production validation.

**Requirements:** PWR-01, PWR-02, DEP-01, DEP-02, DEP-03, TEST-05

**Success Criteria:**
1. `rtcwake` can be tested without shutdown before production use.
2. Power-cycle service refuses shutdown while backup is active.
3. Installer supports `--dry-run`, preserves config, validates units, and records commit/version.
4. Rollback documentation is tested.
5. Seven-day production validation checklist is documented.

**Primary files expected:**
- `bin/power-cycle`
- `systemd/power-cycle.service`
- `systemd/power-cycle.timer`
- `install.sh`
- `uninstall.sh`
- `docs/deployment.md`
- `docs/recovery.md`
- `.planning/phases/06-power-cycle-and-production-rollout/06-03-PLAN.md` — corte operacional, rollback, ciclo 0 e sete ciclos automáticos

## Dependency Notes

- Phase 2 depends on Phase 1 runner/state.
- Phase 3 depends on Phase 2 Docker recovery.
- Phase 4 depends on Phase 3 local snapshot behavior.
- Phase 5 depends on Phase 1 state and benefits from Phase 4 artifact structure.
- Phase 6 should happen last because it changes host power behavior and install flow.

## Immediate Next Step

Preencher os valores de operador e revisar o checkpoint GO em
`.planning/phases/06-power-cycle-and-production-rollout/06-03-PLAN.md`.
Nenhuma mutação de produção ocorre durante o planejamento.
