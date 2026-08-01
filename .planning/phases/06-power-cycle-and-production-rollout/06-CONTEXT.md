# Phase 6: Power Cycle and Production Rollout - Context

**Gathered:** 2026-08-01
**Status:** Ready for planning

<domain>
## Phase Boundary

Complete the V3 implementation by adding the missing installation, removal, power-cycle, rollback, and production-validation tooling. This phase creates and tests the scripts, systemd units, and operator documentation needed to replace V2 safely.

The phase may use a disposable VPS for Linux, Docker, systemd, installer, and `rtcwake` validation. It must stop before changing the production server. Disabling/removing V2, installing V3 on the real server, enabling production timers, and starting the seven-day production observation require a separate explicit conversation with the user.

</domain>

<decisions>
## Implementation Decisions

### Phase Completion
- **D-113:** Phase 6 is implementation work, not only an operational checklist. It must create the missing `install.sh`, `uninstall.sh`, `bin/power-cycle`, power-cycle units, deployment documentation, recovery documentation, and automated tests.
- **D-114:** Code completion and production completion are distinct. The code is complete when Phase 6 implementation and non-production verification pass. The V3 is production-validated only after seven consecutive correct wake, backup, and email cycles on the real server.

### Installation and Cutover Boundary
- **D-115:** Implement and test the deployment tooling now, but do not deploy to the production server during planning or implementation. Stop and discuss the real cutover with the user before any production mutation.
- **D-116:** The intended future operation is to retire V2, install V3, and test V3. The exact production cutover order, including whether V2 files are retained temporarily or removed, remains an explicit deployment-time decision rather than an assumption made by the scripts.
- **D-117:** Installation must be conservative: support `--dry-run`, preserve operator configuration, verify systemd units before activation, record the installed Git commit/version, and never enable timers implicitly.
- **D-118:** Uninstallation/rollback tooling must not destroy configuration, backup artifacts, run history, credentials, or the Git-based recovery path.

### Power Cycle
- **D-119:** Implement the power-cycle script and units in this phase. Automatic shutdown must be opt-in and must refuse to power off while a backup is active.
- **D-120:** Validate `rtcwake` progressively: capability/show check, non-shutdown relative alarm, then a short real off/wake test only on the disposable VPS or later in an explicitly approved production window. Production power-cycle activation is not part of the current implementation run.
- **D-121:** Keep BIOS/cron fallback considerations in the deployment documentation until the real server completes its seven-cycle validation.

### Git History
- **D-122:** Work continues on `main`; no new branch is required. The existing Git history and the V2 installation on the server are the recovery baseline.
- **D-123:** Previously accumulated V3 work is organized into one commit per completed phase. Phase 6 implementation receives its own commit after verification.

### Test Environment
- **D-124:** Ask the user for disposable VPS access only when local implementation reaches tests that require real Linux, Docker, systemd, package tools, or `rtcwake`.
- **D-125:** Credentials supplied for disposable testing are transient operational inputs and must never be written to repository files, planning artifacts, logs, or commits.

### Agent's Discretion
- Exact internal layout and helper functions in `install.sh`, `uninstall.sh`, and `bin/power-cycle`.
- Test fixture design and the split between Bats tests and disposable-VPS verification scripts.
- Versioned installation directory and symlink mechanics, provided the installed commit is recorded and rollback remains deterministic.
- Exact wording and structure of deployment and recovery documentation.

</decisions>

<canonical_refs>
## Canonical References

**Downstream agents MUST read these before planning or implementing.**

### Product and Requirements
- `PLANO_BACKUP_V3.md` - Sections 7, 14, 16, and 17 define progressive `rtcwake` testing, rollout, installer/rollback requirements, and the seven-cycle completion criterion.
- `.planning/ROADMAP.md` - Phase 6 goal, success criteria, and expected files.
- `.planning/REQUIREMENTS.md` - PWR-01, PWR-02, DEP-01, DEP-02, DEP-03, and TEST-05.
- `.planning/PROJECT.md` - project constraints: Bash/systemd, Docker safety priority, secrets outside Git, dry-run deployment, and rollback by commit/version.

### Existing V3 Integration Points
- `bin/backup-run` - installed V3 entry point and the process whose lock/activity must block shutdown.
- `bin/backupctl` - existing operator command and schedule-application behavior.
- `bin/docker-recover` - standalone safety recovery used by systemd.
- `lib/config.sh` - V3 configuration resolution and defaults.
- `systemd/backup.service` - V3 service, Docker recovery hook, and runtime timeout.
- `systemd/backup.timer` - schedule unit that installation may place but must not enable implicitly.
- `systemd/backup-mail-retry.service` and `systemd/backup-mail-retry.timer` - notification retry units included in installation.
- `systemd/backup-watchdog.service` and `systemd/backup-watchdog.timer` - missed-run detection units included in installation.

### Prior Decisions
- `.planning/phases/05-reporting-scheduling/05-CONTEXT.md` - D-110 through D-112 define timer scheduling and defer actual V2 retirement to deployment.
- `.planning/phases/02-docker-safety/02-CONTEXT.md` - Docker recovery guarantees that installation and power-cycle behavior must preserve.
- `.planning/codebase/INTEGRATIONS.md` - systemd, Docker, storage, OneDrive, and email integration boundaries.

</canonical_refs>

<code_context>
## Existing Code Insights

### Reusable Assets
- `bin/backupctl`: established root/operator command style and safe systemd schedule application.
- `lib/config.sh`: configuration lookup without terminating the whole runner.
- `bin/docker-recover`: idempotent recovery command suitable for installer verification and rollback checks.
- Existing Bats stubs under `tests/fixtures/bin-stub/`: pattern for deterministic `systemctl`, `systemd-analyze`, and external-command tests.

### Established Patterns
- Bash scripts use environment-overridable paths so tests never touch production locations.
- systemd services use explicit timeouts and Docker recovery is a mandatory finalizer plus `ExecStopPost`.
- Repository units are installed without implicit activation; the operator chooses when timers become active.
- Secrets and real configuration stay outside Git; only `.example` files are versioned.

### Integration Points
- `install.sh` must install the current V3 `bin/`, `lib/`, `modules/`, configuration examples, and systemd units while preserving existing runtime configuration.
- `uninstall.sh` must disable/remove only V3-managed units and installation pointers without deleting user data or credentials.
- `bin/power-cycle` must inspect backup activity/locking before `sync` and `rtcwake`/shutdown.
- Power-cycle units must remain disabled until explicit operator activation.

</code_context>

<specifics>
## Specific Ideas

- The user wants the scripts implemented and tested first, then a separate conversation at the moment of production installation.
- A disposable VPS is available for destructive or host-level verification that should not run on the production backup server.
- The V2 remains recoverable from Git and from its current server installation until the future cutover.

</specifics>

<deferred>
## Deferred Ideas

- Actual production cutover from V2 to V3.
- Enabling production backup and power-cycle timers.
- Seven-day production observation and final operational sign-off.
- Any decision to permanently delete the installed V2 files.

</deferred>

---

*Phase: 6-Power Cycle and Production Rollout*
*Context gathered: 2026-08-01*
