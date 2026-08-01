# Requirements: Backup System V3

**Defined:** 2026-07-14
**Core Value:** The backup run must never leave services in an unsafe state, and every reported backup result must reflect verified local and remote artifacts.

## v1 Requirements

### Runner and State

- [ ] **RUN-01**: Operator can start a V3 backup run through a stable entry point that creates a unique run ID.
- [ ] **RUN-02**: Each module records status, start time, finish time, duration, exit code, summary, log file, and artifacts in `result.json`.
- [ ] **RUN-03**: A failed module does not stop independent modules from running.
- [ ] **RUN-04**: A dependent module becomes `SKIPPED` when its prerequisite failed or was skipped.
- [ ] **RUN-05**: Concurrent backup runs are rejected through `flock`.

### Docker Safety

- [ ] **DOCK-01**: Backup captures the list of containers running before it stops anything.
- [ ] **DOCK-02**: Backup stops only the captured running containers.
- [ ] **DOCK-03**: Recovery starts only containers captured as initially running.
- [ ] **DOCK-04**: Docker recovery runs after normal rsync completion.
- [ ] **DOCK-05**: Docker recovery also runs on failure, signal, or systemd stop through trap and `ExecStopPost`.
- [ ] **DOCK-06**: Docker recovery records per-container failures without blocking attempts to restore other containers.

### Local Backup

- [ ] **LOCAL-01**: Storage mount checks return structured module statuses instead of aborting the whole flow.
- [ ] **LOCAL-02**: SMART collection records structured warnings and failures for the report.
- [ ] **LOCAL-03**: Preflight validates required config, paths, available tools, and plausible system time.
- [ ] **LOCAL-04**: Rsync records real exit code and useful stats without using `--progress` in service logs.
- [ ] **LOCAL-05**: Rsync failure restores Docker and skips archive/cloud modules.

### Archive and OneDrive

- [ ] **ARC-01**: Archive is created only after Docker has been restored.
- [ ] **ARC-02**: Local archive validation records size and SHA-256.
- [ ] **OD-01**: OneDrive upload uses direct `rclone copyto` to a `.partial` remote path.
- [ ] **OD-02**: Remote artifact is promoted to final name only after verification.
- [ ] **OD-03**: Retention removes only validated artifacts and never removes the last valid remote backup.
- [ ] **OD-04**: Old `.partial` files are cleaned separately from final validated backups.

### Reporting and Scheduling

- [ ] **REP-01**: Daily report reads `result.json` instead of inferring backup status from log text.
- [ ] **REP-02**: Email report runs for success, warning, failure, and skipped-module outcomes.
- [ ] **REP-03**: SMTP failure stores a retryable local spool entry.
- [ ] **SCH-01**: Backup runs from `backup.timer`, not from boot-enabled `backup.service`.
- [ ] **SCH-02**: Default backup schedule is 06:30 and can be changed through config/drop-in.
- [ ] **SCH-03**: Report timer is disabled after integrated reporting is active.

### Power Cycle and Deployment

- [x] **PWR-01**: Operator can test `rtcwake` without shutdown before enabling production power cycle.
- [x] **PWR-02**: Power-cycle timer schedules relative wake and shutdown only when backup is not active.
- [x] **DEP-01**: Installer supports dry-run and preserves existing config.
- [x] **DEP-02**: Installed version/commit is recorded for rollback.
- [x] **DEP-03**: Rollback path is documented and tested.

### Verification

- [ ] **TEST-01**: Tests cover module failure, dependency skip, and finalizer execution.
- [ ] **TEST-02**: Tests cover Docker restore after `SIGTERM` and timeout-like stop.
- [ ] **TEST-03**: Tests cover OneDrive upload partial/final promotion logic.
- [ ] **TEST-04**: Tests cover report status for local success but cloud failure.
- [x] **TEST-05**: systemd units pass verification before install.

## v2 Requirements

### Future Backup Strategy

- **REST-01**: Restic CLI backup to AWS S3 is implemented as an independent project.
- **REST-02**: Backrest, if used, is optional for browsing/restore and does not own the active schedule.
- **STACK-01**: Each compose stack can define source paths, dump hooks, stop/start scope, and timeout.

### Reporting Enhancements

- **REP2-01**: Report can be rendered as simple HTML after the text report is stable.
- **REP2-02**: Monthly restore-test evidence appears in the report.

## Out of Scope

| Feature | Reason |
|---------|--------|
| Restic/Backrest in V3 flow | Planned separately to avoid scheduler and responsibility overlap |
| Full per-compose backup in first V3 | Larger behavior change; first V3 keeps global short stop window |
| Automatic disk replacement/remediation | Hardware issue, not a software feature |
| Cold storage tiering for active Restic repo | Future Restic project only, and high restore/prune complexity |

## Traceability

| Requirement | Phase | Status |
|-------------|-------|--------|
| RUN-01 | Phase 1 | Pending |
| RUN-02 | Phase 1 | Pending |
| RUN-03 | Phase 1 | Pending |
| RUN-04 | Phase 1 | Pending |
| RUN-05 | Phase 1 | Pending |
| DOCK-01 | Phase 2 | Pending |
| DOCK-02 | Phase 2 | Pending |
| DOCK-03 | Phase 2 | Pending |
| DOCK-04 | Phase 2 | Pending |
| DOCK-05 | Phase 2 | Pending |
| DOCK-06 | Phase 2 | Pending |
| LOCAL-01 | Phase 3 | Pending |
| LOCAL-02 | Phase 3 | Pending |
| LOCAL-03 | Phase 3 | Pending |
| LOCAL-04 | Phase 3 | Pending |
| LOCAL-05 | Phase 3 | Pending |
| ARC-01 | Phase 4 | Pending |
| ARC-02 | Phase 4 | Pending |
| OD-01 | Phase 4 | Pending |
| OD-02 | Phase 4 | Pending |
| OD-03 | Phase 4 | Pending |
| OD-04 | Phase 4 | Pending |
| REP-01 | Phase 5 | Pending |
| REP-02 | Phase 5 | Pending |
| REP-03 | Phase 5 | Pending |
| SCH-01 | Phase 5 | Pending |
| SCH-02 | Phase 5 | Pending |
| SCH-03 | Phase 5 | Pending |
| PWR-01 | Phase 6 | Complete |
| PWR-02 | Phase 6 | Complete |
| DEP-01 | Phase 6 | Complete |
| DEP-02 | Phase 6 | Complete |
| DEP-03 | Phase 6 | Complete |
| TEST-01 | Phase 1 | Pending |
| TEST-02 | Phase 2 | Pending |
| TEST-03 | Phase 4 | Pending |
| TEST-04 | Phase 5 | Pending |
| TEST-05 | Phase 6 | Complete |

**Coverage:**
- v1 requirements: 38 total
- Mapped to phases: 38
- Unmapped: 0

---
*Requirements defined: 2026-07-14*
*Last updated: 2026-07-14 after initial roadmap creation*
