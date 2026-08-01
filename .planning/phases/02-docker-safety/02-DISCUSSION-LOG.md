# Phase 2: Docker Safety - Discussion Log

> **Audit trail only.** Do not use as input to planning, research, or execution agents.
> Decisions are captured in CONTEXT.md; this log preserves the alternatives considered.

**Date:** 2026-07-25
**Phase:** 2-Docker Safety
**Areas discussed:** Container identity, capture state location, stop strategy, restore ordering and success criteria, retries, test isolation, systemd wiring, daemon unavailability

---

## Container Identity and Capture

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Captured fields | ID only; ID + name; ID + name + compose project with ID→name fallback | ID + name |
| Capture at all | Capture running set; stop/start everything as V2 does | Capture running set |

**User's choice:** The proposed ID + name + compose-project scheme with recreated-container fallback resolution was rejected as complexity that the current environment does not justify. In this environment there are no intentionally stopped containers; today the operation is a blanket stop followed by a blanket start.

**Notes:** Capture is retained because it is the property that distinguishes V3 from V2 (DOCK-01..DOCK-03) and costs a single `docker ps` call. The container name is kept alongside the ID because per-container reporting (DOCK-06) and the daily email are unreadable with IDs alone. Dropped: compose project/service metadata, and the ID-disappeared→resolve-by-name fallback path.

---

## Capture State Location

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| State file location | `/run` only (tmpfs); durable only; both | Both |

**User's choice:** Keep a durable copy as well, for eventualities.

**Notes:** `/run/backup-system/docker-running.list` is the operational file consumed by `ExecStopPost`; a durable copy lives in the run directory for reporting and post-mortem. The `/run` file must also carry the run ID and run directory path, otherwise `bin/docker-recover` invoked standalone by systemd (after the main process is already dead) has no way to know which `result.json` to update.

---

## Stop Strategy

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Stop mode | Single parallel `docker stop`; sequential per container; per-stack sequencing | Single parallel `docker stop` |

**User's choice:** Matches today's behavior — a general stop, then the copy runs with no files in use, then the start.

**Notes:** Per-container verification still follows the parallel stop, with `docker kill` escalated only to containers that did not stop within the timeout. Per-stack sequencing remains deferred to `STACK-01`.

---

## Restore Ordering and Success Criteria

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Restore order | Start all at once; reverse capture order; group by compose project | Start all at once |
| Success definition | `docker start` exit code; container in `running` state after a wait; wait for healthcheck `healthy` | `running` state after a wait |

**User's choice:** Just start them all; no value seen in fine-grained start/stop ordering. Not all containers define a healthcheck, so at most: start, wait a few seconds, find any that are failed or not up, and start those again. Containers sometimes take time to come up, and some stop because a dependency was missing, which a second start resolves.

**Notes:** This makes the retry pass the remedy for dependency-ordering problems, which is why explicit ordering is unnecessary. Healthcheck `healthy` is explicitly out of scope because many containers define no healthcheck and waiting would extend the run.

---

## Retries and Failure Isolation

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Retry policy | 3 attempts at 5s/15s/30s, configurable; fixed single retry; unbounded | 3 attempts, configurable |

**User's choice:** Yes to retries. The important thing is that the process does not stop.

**Notes:** The user reported the concrete production failure this must prevent: the tar.gz step is currently timing out, and that timeout prevents both the container start and the cloud copy from happening at all. One part must not block another. Phase 1 already established the finalizer contract; Phase 2 connects real Docker recovery to it.

---

## Test Isolation

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Test approach | `docker` stub for bats + dedicated throwaway containers; stub only; real Docker only | Stub + dedicated containers |
| Capture name filter | Config option limiting capture to matching names; no filter | No filter |

**User's choice:** The test VPS has some containers already, but a dedicated folder can be created to centralize the test there with a few real containers acting as mocks. On a follow-up, the proposed name filter was declined: it is unnecessary, and while a real test may cause some disruption on the VPS because of Chatwoot, that is not considered serious.

**Notes:** Declining the filter means capture always behaves exactly as it will in production, with no test-only code path. The trade-off is that a real-Docker test touching the whole host can stop the unrelated stacks, so the destructive test is kept out of the default `bats tests/` run and ends with an unconditional recovery attempt.

---

## systemd Wiring

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Unit strategy | Repoint existing `backup.service`; add separate `backup-v3.service` | Repoint existing unit |

**User's choice:** The reason for using the test VPS is to test the new system without worrying about the old one. Once everything is validated, the transition is considered separately.

**Notes:** The recommendation had been a separate unit to make accidental production execution impossible; the user's rationale supersedes it, since the test VPS has no V2 installation to conflict with and the production server keeps running its own already-installed unit copy until an explicit deployment. Boot-enablement (`[Install]`) is left untouched here and remains SCH-01 in Phase 5.

---

## Docker Daemon Unavailable

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Unreachable daemon | Treat as nothing-running and continue; fail the run; skip dependents | Treat as stopped and continue |

**User's choice:** An unavailable Docker is considered unlikely, but if it happens, treat it as stopped and continue.

---

## Agent's Discretion

- Exact wait interval before evaluating post-start container state.
- `docker` stub implementation details and fixture scenarios.
- Layout of the durable capture JSON.
- Reason-code names within the established `DOCKER_*` prefix convention.

## Deferred Ideas

- Per-stack or per-container stop/backup/start sequencing with source mappings and dump hooks (`STACK-01`).
- Waiting for healthcheck `healthy` state as a restore success criterion.
- Watchdog timer that independently detects a pending capture file with stopped containers (`PLANO_BACKUP_V3.md` §5.3).

---

## Hard Stop Failure: Skip or Proceed (raised during planning)

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Container survives `docker kill` | Mark stop FAILED so the snapshot is SKIPPED; proceed with the snapshot and degrade to WARNING | Proceed with WARNING |

**User's choice:** Proceed with the snapshot anyway, but with a warning that the stop did not work and a kill was required.

**Notes:** The plan had initially taken the conservative option, reasoning that a container still writing makes the snapshot untrustworthy. The user's priority is that a stop problem must never cost the day's backup. Consequence: the stop module has no `FAILED` outcome at all, so it can never make the snapshot `SKIPPED` through the dependency rules. Truthfulness is preserved by degrading the run aggregate to `WARNING` and naming the affected containers in `issues[]`, distinguishing containers that needed a kill from containers that were still running during the snapshot.
