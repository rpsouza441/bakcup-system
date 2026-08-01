# Phase 2: Docker Safety - Context

**Gathered:** 2026-07-25
**Status:** Ready for planning

<domain>
## Phase Boundary

Deliver production Docker capture, stop, and recovery on top of the Phase 1 runner. In scope: capturing the set of containers running before anything is stopped, stopping only that set, restoring only that set, verifying containers are actually running afterwards, retrying only the ones still down, recording per-container outcomes in `result.json`, an idempotent standalone `bin/docker-recover` safe to call with no pending state, trap-based recovery for interrupted runs, and `ExecStopPost` recovery in the systemd unit.

Out of scope: the real rsync/snapshot module (Phase 3), archive and OneDrive behavior (Phase 4), reporting and scheduling (Phase 5), installer/rollback/power-cycle (Phase 6). The rsync slot in the pipeline stays a fixture placeholder in this phase so the Docker window can be exercised end to end. Boot-enablement of the unit remains SCH-01 in Phase 5.

</domain>

<decisions>
## Implementation Decisions

### Container Capture
- **D-23:** Capture is a single `docker ps` snapshot recording container **ID and name only**. Compose project/service metadata and ID-to-name fallback resolution were considered and rejected as unjustified complexity for this environment.
- **D-24:** Capture is performed even though this environment currently has no intentionally stopped containers. It is the property that prevents V2's behavior of starting containers that were not previously running, and satisfies DOCK-01 through DOCK-03 at the cost of one `docker ps` call.
- **D-25:** The container name is persisted alongside the ID because per-container reporting (DOCK-06) and the daily email are unusable with IDs alone.
- **D-26:** If a captured container ID no longer exists at restore time, it is recorded as an item in `issues[]` and does not block restoration of the remaining containers.

### Capture State Persistence
- **D-27:** Capture state is written to `/run/backup-system/docker-running.list` as the operational file consumed by `ExecStopPost`, and duplicated to `/var/lib/backup-system/runs/<run-id>/docker-captured.json` as a durable copy for reporting and post-mortem.
- **D-28:** The `/run` state file carries the run ID and the run directory path, so `bin/docker-recover` invoked standalone by systemd after the main process has died can still write its outcome into the correct `result.json`.
- **D-29:** Capture state is removed only after recovery has been confirmed, never before.

### Stop Behavior
- **D-30:** All captured containers are stopped in a single parallel `docker stop -t <timeout>` invocation, to keep the downtime window as short as possible. This matches the current production behavior of a blanket stop.
- **D-31:** After the parallel stop, each container is verified individually and `docker kill` is escalated only to those still running. Individual stop failures are recorded per container without aborting the stop phase.
- **D-44:** The stop module never returns `FAILED`. A stop problem must not cost the day's backup, so the snapshot proceeds even when a container survived `docker kill`. Degraded outcomes are `WARNING`: `DOCKER_STOP_ESCALATED_TO_KILL` when a kill was needed, `DOCKER_STOP_STILL_RUNNING` when a container was still running during the snapshot, with every affected container named in `issues[]`. The run aggregate becomes `WARNING`, so the result is never reported as a clean success.

### Restore Behavior
- **D-32:** All captured containers are started in a single `docker start` invocation. No dependency ordering, no reverse ordering, and no per-stack sequencing.
- **D-33:** Restore success means the container is observed in `running` state after a short wait, not merely a zero exit status from `docker start`. A container that starts and then dies must be reported as failed, not as success.
- **D-34:** Waiting for healthcheck `healthy` state is explicitly not a success criterion, because many containers define no healthcheck and waiting would extend the run.
- **D-35:** Containers not running after the wait are retried. The retry pass is also the deliberate remedy for containers that failed because a dependency was still starting, which is why explicit start ordering is unnecessary.
- **D-36:** Retry policy is 3 attempts with 5s/15s/30s backoff, both count and intervals configurable, operating only on containers still down.

### Failure Isolation
- **D-37:** Docker restore is a mandatory finalizer and can never be blocked by archive, upload, or cleanup failures or timeouts. This directly targets the current production failure mode in which the tar.gz step times out and prevents both container restart and the cloud copy from running at all.
- **D-38:** An unreachable Docker daemon is treated as "nothing was running": the stop module returns `WARNING` with a daemon-unavailable reason code, the backup proceeds, and restore completes as a successful no-op.

### Testing and Test-Host Safety
- **D-39:** Two test layers are required. A `docker` command stub on `PATH` provides deterministic bats coverage of hard-to-provoke cases (container that will not stop, container that exits right after start, vanished container, daemon down). Real throwaway containers on the test VPS cover genuine Docker interaction.
- **D-40:** No capture name-filter is implemented. A filter was proposed to keep integration tests away from the test VPS's unrelated live workloads, and was declined: capture always covers every running container, exactly as production will behave. The user accepted that a real-Docker test may briefly disrupt Chatwoot and the other stacks on that host and considers it acceptable.
- **D-41:** Because capture is unfiltered, the destructive whole-host Docker test is kept out of the default `bats tests/` run and lives in a separately invoked script, so a routine test run cannot stop the test host's stacks by accident. Non-destructive real-Docker coverage uses dedicated disposable containers in their own directory.
- **D-41a:** Any script that stops all host containers must finish with an unconditional recovery attempt, so a bug in the code under test cannot leave the host's containers down.

### systemd Wiring
- **D-42:** The existing `systemd/backup.service` is repointed to `bin/backup-run` and gains `ExecStopPost=` calling `bin/docker-recover`, `TimeoutStartSec=6h`, `TimeoutStopSec=10min`, and `KillMode=control-group`. The production server continues running its already-installed V2 unit copy; the transition is handled separately after validation.
- **D-43:** The unit's `[Install]` section and boot-enablement are not changed in this phase; that remains SCH-01 in Phase 5.

### Agent's Discretion
- Exact wait interval before evaluating post-start container state.
- `docker` stub implementation and fixture scenario layout.
- Structure of the durable capture JSON file.
- Specific reason-code names within the `DOCKER_*` prefix convention.

</decisions>

<canonical_refs>
## Canonical References

**Downstream agents MUST read these before planning or implementing.**

### Product and Architecture
- `PLANO_BACKUP_V3.md` - especially §5 (Docker recovery layers, capture, `ExecStopPost`, watchdog), §3.1-3.2 (failure isolation and continuity rules), §4.1 (minimizing downtime), §15 (test matrix rows for SIGTERM, container that will not start, container already stopped).
- `.planning/REQUIREMENTS.md` - DOCK-01 through DOCK-06 and TEST-02.
- `.planning/ROADMAP.md` - Phase 2 goal, success criteria, and expected files.
- `.planning/phases/02-docker-safety/02-DISCUSSION-LOG.md` - alternatives considered (audit only, not planning input).

### Phase 1 Foundation (already implemented and verified)
- `lib/runner.sh` - `register_module --finalizer`, dependency handling, trap handler, aggregate status. Docker recovery attaches here as a finalizer.
- `lib/state.sh` - `module_set_result` with an `issues[]` JSON array parameter, used for per-container outcomes.
- `lib/logging.sh` - `log_module`, `log_module_retry_marker` for retry attempt markers.
- `lib/reason-codes.sh` - central catalog plus `register_reason_code`; Phase 2 adds the `DOCKER_*` codes.
- `.planning/phases/01-foundation-runner-and-state/01-PLAN.md` - established paths, schema, and conventions.

### Brownfield Codebase
- `services/docker-control.sh` - the V2 implementation being replaced; shows current stop timeout and kill escalation, and the `docker ps -a -q` start-everything bug.
- `systemd/backup.service` - current unit to be repointed.
- `.planning/codebase/V3_GAP_MAP.md` - Docker migration steps.

</canonical_refs>

<code_context>
## Existing Code Insights

### What V2 Does Wrong (the specific bugs to fix)
- `services/docker-control.sh::start_containers` uses `docker ps -a -q`, which starts **every** container including ones that were already stopped before the backup. This is the core DOCK-03 violation.
- `stop_containers` uses `docker ps -q` at stop time with no persisted record, so nothing downstream knows what was running.
- Unquoted `$containers` word-splitting is relied on to pass multiple IDs; V3 should use arrays for the same effect safely.
- `set -e` at the top plus a fixed `sleep 5` after stopping; no per-container verification and no structured result.
- There is no trap and no `ExecStopPost`, so a signal or timeout leaves containers down. In the current production flow Docker start sits near the end, after TAR and OneDrive, which is why a tar.gz timeout currently leaves containers stopped.

### Reusable From Phase 1
- Modules run as subprocesses whose exit code maps to status: `0` = SUCCESS, `2` = WARNING, anything else = FAILED.
- Modules may write a reason code and a human summary to `$MODULE_REASON_FILE` and `$MODULE_SUMMARY_FILE`.
- `module_set_result` accepts an `issues_json` array, which is the intended carrier for per-container results.
- The finalizer trap handler is already proven to survive `SIGTERM`, `SIGINT`, `SIGHUP`, and to mark an interrupted module as failed before running finalizers.
- Path overrides `BACKUP_STATE_DIR`, `BACKUP_LOG_DIR`, `BACKUP_RUNTIME_DIR` exist so tests never touch real system paths.

### Integration Points
- `modules/docker-stop.sh` runs before the snapshot; `modules/docker-start.sh` is registered with `--finalizer`.
- `bin/docker-recover` is a standalone idempotent entry point shared by the finalizer path and systemd `ExecStopPost`.
- `bin/backup-run` registers the real Docker modules while the snapshot slot stays a fixture placeholder until Phase 3.

</code_context>

<specifics>
## Specific Ideas

- Retrying failed containers substitutes for dependency ordering: a container that died because its database was not up yet simply succeeds on the second attempt. This is why start order was deliberately left unmanaged.
- Keep the stop window strictly around the snapshot. Everything expensive (archive, upload, cleanup) must run with containers already back up.
- Per-container failures must be visible in the report by name, and must never collapse a valid backup into a failed backup (D-06 two-dimension status from Phase 1).

</specifics>

<deferred>
## Deferred Ideas

- Per-stack stop/backup/start sequencing with source mappings and dump hooks (`STACK-01`).
- Healthcheck-based restore verification.
- Independent watchdog timer that detects a pending capture file alongside stopped containers (`PLANO_BACKUP_V3.md` §5.3).

</deferred>

---

*Phase: 2-Docker Safety*
*Context gathered: 2026-07-25*


---

## Decisions Added During Execution

These were not foreseen during planning. Each came from a defect observed while
validating against real Docker and real systemd, not from static review.

- **D-45:** Recovery recomputes the set of down containers from scratch at the top of every attempt, over the whole captured set, instead of classifying once up front. A container in the middle of shutting down still reports `Running=true`, so a one-shot classification dismissed it as "already up", skipped it, and it then finished stopping and stayed down while recovery reported success. Observed for real when systemd stopped a run during the stop phase: 4 of 19 containers were left down.
- **D-46:** The settle wait always happens before the verdict, even when no container looked down initially, for the same reason: a container that looks up right now may be seconds from being down.
- **D-47:** The module contract gains `$MODULE_STATUS_FILE`. A module may declare its own final status, which overrides the status derived from its exit code. This exists because a finalizer invoked from inside a signal handler can complete its work successfully and still have bash's `wait` report a signal-derived code: under `systemctl stop`, Docker recovery restored every container and was nonetheless recorded as `FAILED`. A module killed part-way never writes the file, so the exit code remains the correct fallback. The real exit code is still recorded in `result.json` so nothing is hidden.
- **D-48:** The finalizer stage disables further `INT`/`TERM`/`HUP` handling while it runs. Restoring Docker is the one operation that must complete, and a repeated signal would otherwise cut short the wait for it.
- **D-49:** The trap handler records an interrupted module as `FAILED`/`MODULE_SIGNALED` even when its child process is already dead. systemd's `KillMode=control-group` signals every process in the unit, so the module usually dies before the handler runs; making the recording conditional on the child still being alive left the module stuck at `RUNNING`, the stale state D-13 forbids.
- **D-50:** The trap handler also computes and writes the aggregate statuses before finishing, so a run killed mid-flight leaves the report something truthful instead of two null fields.
- **D-51:** The runner exports the run context (`BACKUP_RUN_ID`, `BACKUP_RUN_DIR`, and the path overrides) to module subprocesses. These were ordinary shell variables, so modules could not tell which run they belonged to and `docker-stop` could not write its capture beside the run state.
- **D-52:** `tests/integration.bats` loads the docker stub. Once `bin/backup-run` gained the real stop module, a routine `bats tests/` run stopped every container on the host. A default test run must never touch real containers; the destructive path stays opt-in per D-41.
