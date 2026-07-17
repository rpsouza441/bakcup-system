# Phase 1: Foundation Runner and State - Context

**Gathered:** 2026-07-17
**Status:** Ready for planning

<domain>
## Phase Boundary

Build the V3 execution foundation without porting the real backup modules yet: a stable runner entry point, unique run IDs, atomic structured state, per-module logs, dependency-based skips, finalizer support, aggregate results, and `flock` protection. Fake modules and WSL-oriented tests must prove failure isolation, dependency skipping, and finalizer execution. Production Docker recovery belongs to Phase 2; real storage, rsync, archive, cloud, reporting, and deployment behavior remain in their roadmap phases.

</domain>

<decisions>
## Implementation Decisions

### Module Dependency Graph
- **D-01:** Preflight checks are granular capabilities. A missing requirement blocks only modules that depend on that capability; independent modules continue.
- **D-02:** A failed prerequisite produces `SKIPPED` with a machine-readable reason such as `DEPENDENCY_FAILED`.
- **D-03:** A failed rsync makes the local snapshot invalid. Docker recovery runs immediately, while archive, archive validation, upload, and remote verification are skipped.
- **D-04:** Docker recovery is operationally independent from artifact processing. If rsync succeeded, archive and cloud processing continue even when one or more containers fail to restart.
- **D-05:** Container restart retries target only containers that remain failed and use backoff. Successful containers are not restarted again, and retries do not block archive or cloud work.
- **D-06:** Backup integrity and operational recovery have separate authoritative statuses. Email subjects expose both dimensions, for example `[BACKUP:SUCCESS][DOCKER:FAILED]` and `[BACKUP:SUCCESS][DOCKER:SUCCESS]`. A Docker failure must not rewrite a valid backup result as a failed backup.
- **D-07:** Docker recovery and reporting are mandatory finalizers and run despite prior module failures. Phase 1 proves this contract with fake modules; Phase 2 implements the production Docker behavior.

### Module Result Contract
- **D-08:** Module lifecycle status uses the fixed enum `PENDING`, `RUNNING`, `SUCCESS`, `WARNING`, `FAILED`, or `SKIPPED`.
- **D-09:** Result reasons use textual, module-prefixed enum codes such as `RSYNC_EXIT_NONZERO`, `DOCKER_START_TIMEOUT`, and `RCLONE_VERIFY_FAILED`.
- **D-10:** Reason codes come from a centrally validated catalog. Unknown values fall back to `<MODULE>_UNKNOWN_ERROR` rather than entering state as arbitrary strings.
- **D-11:** A module with multiple failures records one primary `reason_code` and an `issues[]` collection with item-level code and context.
- **D-12:** Human-readable `summary` remains separate from enum fields. Automation identifies results through statuses and reason codes, not by parsing prose.
- **D-13:** `result.json` is persisted atomically at every lifecycle transition, including `RUNNING`, retries, completion, failure, and skip. Interrupted runs must retain useful partial state.

### Per-Module Logs
- **D-14:** Each module has one chronological log that combines stdout and stderr in their observed order.
- **D-15:** Module logs retain complete command output. `orchestrator.log` contains only runner lifecycle events, module start/finish status, and concise summaries.
- **D-16:** Messages emitted by V3 code include timestamp, level, and enum event/reason code. Output produced by external tools such as rsync, tar, rclone, and Docker remains unmodified in the module log.
- **D-17:** Retries append to the same module log with explicit attempt and next-delay markers; they do not create separate attempt files.
- **D-18:** Run logs follow `/var/log/backup-system/runs/<run-id>/orchestrator.log` and `/var/log/backup-system/runs/<run-id>/modules/<module>.log`. Structured state follows `/var/lib/backup-system/runs/<run-id>/result.json`.

### Development, Validation, and Deployment Constraints
- **D-19:** V3 is developed off-server as the replacement system. The currently installed V2 server remains untouched while development proceeds; there is no production coexistence requirement.
- **D-20:** Primary script and integration validation runs under WSL. Checks that require the actual disks, Docker workloads, systemd environment, or production credentials may be completed on the server.
- **D-21:** The first server run is manual with services and timers disabled. Scheduling is activated only after Docker state, snapshot, TAR, cloud artifact, and reporting are validated.
- **D-22:** Production deployment uses versioned release directories and a `current` symlink. Runtime configuration and state remain outside release directories so rollback does not replace them.

### Agent's Discretion
- Exact backoff intervals and retry count, provided they are configurable, bounded, logged, and operate only on failed items.
- Exact JSON manipulation tool and internal library layout, provided writes are atomic and the Bash/systemd base is preserved.
- Detailed reason-code catalog organization and schema versioning.
- WSL test harness structure, fixtures, and command fakes.

</decisions>

<canonical_refs>
## Canonical References

**Downstream agents MUST read these before planning or implementing.**

### Product and Architecture
- `PLANO_BACKUP_V3.md` - Source architecture, module flow, state model, Docker recovery rules, test scenarios, and rollout guidance.
- `.planning/PROJECT.md` - Core value, constraints, scope boundaries, and project-level decisions.
- `.planning/ROADMAP.md` - Phase boundaries, ordering, goals, and dependencies.
- `.planning/REQUIREMENTS.md` - Phase 1 requirements RUN-01 through RUN-05 and TEST-01, plus cross-phase contracts shaped by this discussion.

### Brownfield Codebase
- `.planning/codebase/V3_GAP_MAP.md` - Migration map from the current script chain to the V3 runner/finalizer architecture.
- `.planning/codebase/ARCHITECTURE.md` - Current control flow, error model, and target runner structure.
- `.planning/codebase/STACK.md` - Runtime tools, paths, configuration, and missing test/tooling support.
- `.planning/codebase/INTEGRATIONS.md` - Existing systemd, Docker, rclone, SMART, email, and storage integration boundaries.

</canonical_refs>

<code_context>
## Existing Code Insights

### Reusable Assets
- `lib/common.sh`: existing configuration and logging helpers are migration inputs, but its immediate exits must not control the V3 runner.
- `backup-orchestrator.sh::run_service`: demonstrates current subprocess invocation and failure capture; V3 replaces its binary critical/noncritical model with structured statuses and dependencies.
- `services/*.sh`: existing operational commands can inform later module ports after the Phase 1 runner contract is proven.

### Established Patterns
- Bash scripts and systemd oneshot units are the required runtime base.
- Runtime configuration is sourced from files under the installed `config/` path; secrets remain outside Git.
- Current scripts commonly use `set -e` and `exit`, so the runner must execute modules as subprocesses and capture their exit codes without terminating the queue.
- The repository has no current test framework; Phase 1 must introduce a lightweight WSL-compatible approach appropriate for Bash.

### Integration Points
- `bin/backup-run` becomes the stable V3 entry point.
- `lib/state.sh`, `lib/logging.sh`, and a runner helper own state, logs, dependencies, and finalizers.
- `/var/lib/backup-system/runs/` stores durable run state; `/var/log/backup-system/runs/` stores run and module logs; `/run/backup-system/` stores locks and transient runtime data.
- Phase 2 will connect production Docker capture/recovery to the generic finalizer and retry contracts established here.

</code_context>

<specifics>
## Specific Ideas

- Keep Docker stopped only for the cold rsync window. Restore it immediately after rsync; TAR creation and rclone upload operate from the second disk.
- Report backup and Docker recovery independently instead of collapsing them into one ambiguous status.
- Prefer readable enum codes over numeric identifiers so logs, JSON, and email diagnostics are searchable without a separate lookup table.

</specifics>

<deferred>
## Deferred Ideas

- Stop, back up, and restart containers one at a time using per-container or per-stack source mappings. This requires volume/source ownership and application-consistency hooks and belongs with future requirement `STACK-01`, not Phase 1.

</deferred>

---

*Phase: 1-Foundation Runner and State*
*Context gathered: 2026-07-17*
