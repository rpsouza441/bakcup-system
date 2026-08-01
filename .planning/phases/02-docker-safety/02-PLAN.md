# Phase 2: Docker Safety - Plan

**Created:** 2026-07-25
**Status:** Ready for implementation
**Requirements covered:** DOCK-01, DOCK-02, DOCK-03, DOCK-04, DOCK-05, DOCK-06, TEST-02

> Inputs: `02-CONTEXT.md` (decisions D-23..D-43), `02-DISCUSSION-LOG.md`,
> `PLANO_BACKUP_V3.md` §5 and §15, `services/docker-control.sh` (V2 code being replaced),
> `.planning/phases/01-foundation-runner-and-state/01-PLAN.md` (established conventions).

---

## 1. Phase Goal (recap)

Guarantee that containers running before a backup are running after it, under every exit
path: normal completion, module failure, signal, and systemd stop. Containers that were not
running must stay not running. Per-container outcomes must be visible by name.

## 2. Success Criteria (from ROADMAP.md, verbatim contract)

1. Backup captures only initially running containers.
2. Stop/start logic preserves initially stopped containers.
3. `bin/docker-recover` is idempotent and safe when no pending state exists.
4. Trap recovery works for interrupted runs.
5. `systemd/backup.service` includes `ExecStopPost` recovery.

## 3. Deliverables / File Map

```
lib/docker.sh                    # capture, stop, start, verify, state read/write helpers
modules/docker-stop.sh           # capture + stop, runs before the snapshot
modules/docker-start.sh          # finalizer; thin wrapper over bin/docker-recover
bin/docker-recover               # standalone idempotent recovery (finalizer + ExecStopPost)
lib/runner.sh                    # MODIFIED: add MODULE_ISSUES_FILE to the module contract
lib/reason-codes.sh              # MODIFIED: add the DOCKER_* catalog entries
bin/backup-run                   # MODIFIED: register real docker modules
systemd/backup.service           # MODIFIED: ExecStart -> bin/backup-run, ExecStopPost, timeouts
config/backup.conf.example       # MODIFIED: DOCKER_* tunables
tests/fixtures/docker-stub/docker    # deterministic docker command stub
tests/docker-stop.bats
tests/docker-recover.bats
tests/docker-lifecycle.bats      # runner-level: finalizer + SIGTERM (TEST-02)
tests/real-docker-check.sh       # opt-in, real Docker, dedicated bkptest-* containers
tests/real-docker-fullhost.sh    # opt-in, DESTRUCTIVE whole-host test, not part of bats
```

`services/docker-control.sh` and `backup-orchestrator.sh` are left untouched. `modules/`
gains its first two real modules; the snapshot slot stays a fixture placeholder until Phase 3.

## 4. Design Details

### 4.1 Module contract extension (`lib/runner.sh`)

Phase 1 gives modules `$MODULE_REASON_FILE` and `$MODULE_SUMMARY_FILE`. DOCK-06 needs
per-container detail, so add a third channel:

- `$MODULE_ISSUES_FILE` — module may write a JSON array, e.g.
  `[{"code":"DOCKER_START_FAILED","context":"chatwoot-postgres-1"}]`.
- `run_single_module` reads it, validates it with `jq -e 'type == "array"'`, and passes it
  through to `module_set_result`'s existing `issues_json` parameter.
- Invalid or absent content falls back to `[]` and logs a WARN. Malformed JSON from a module
  must never corrupt `result.json`.

This is additive and benefits every later module, not just Docker.

### 4.2 Capture state files

Two files, same JSON schema (D-27). `jq` is already a hard dependency, so both are JSON;
the `/run` filename keeps the name documented in `PLANO_BACKUP_V3.md` §5.2 so the
`ExecStopPost` command line matches the source plan.

- Operational: `/run/backup-system/docker-running.list` (JSON despite the `.list` name)
- Durable: `<run_dir>/docker-captured.json`

```json
{
  "schema_version": 1,
  "run_id": "20260725T144036+0000",
  "run_dir": "/var/lib/backup-system/runs/20260725T144036+0000",
  "captured_at": "2026-07-25T14:40:36+00:00",
  "containers": [
    { "id": "a1b2c3d4e5f6", "name": "chatwoot-waha-postgres-1" }
  ]
}
```

`run_id`/`run_dir` are mandatory: `bin/docker-recover` invoked by `ExecStopPost` runs after
the main process is gone and has no other way to find the right `result.json` (D-28).

### 4.3 Capture and stop (`modules/docker-stop.sh`)

1. Probe the daemon (`docker info`). Unreachable → write an empty capture file, exit `2`
   (WARNING) with `DOCKER_DAEMON_UNAVAILABLE`. The backup proceeds (D-38).
2. Capture with `docker ps --format '{{.ID}}\t{{.Names}}'` (D-23). No filtering (D-40).
3. Write both state files **before stopping anything**. A crash between capture and stop must
   still leave a recoverable record.
4. Empty capture → exit `0` with `DOCKER_NO_CONTAINERS_RUNNING`.
5. Stop all captured IDs in one call: `docker stop -t "$DOCKER_STOP_TIMEOUT" "${ids[@]}"`
   (D-30, parallel, shortest downtime). IDs are passed as a bash array, not via unquoted
   word-splitting as V2 does.
6. Verify each container individually with `docker inspect -f '{{.State.Running}}'`:
   - not running → fine
   - still running → escalate `docker kill` for that container only (D-31)
   - `inspect` fails (container gone) → record `DOCKER_CONTAINER_MISSING`, not a stop failure
7. Module status — **the stop module never returns `FAILED`** (D-44). A stop problem must not
   cost the day's backup, so every degraded outcome is a `WARNING`, which the dependency rules
   treat as a met prerequisite and therefore lets the snapshot proceed:
   - all stopped cleanly → `SUCCESS`
   - one or more needed `docker kill` → `WARNING`, `DOCKER_STOP_ESCALATED_TO_KILL`
   - one or more still running even after `kill` → `WARNING`, `DOCKER_STOP_STILL_RUNNING`
   Every affected container is named in `issues[]` with its own code, so the report states
   exactly which containers were killed and which were still writing during the snapshot.
   When both conditions occur, the primary `reason_code` is the more severe
   `DOCKER_STOP_STILL_RUNNING` and the kill escalations remain visible as issue items (D-11).

### 4.4 Recovery (`bin/docker-recover`)

Single implementation shared by the finalizer and `ExecStopPost` (D-37, DOCK-05).
Usage: `docker-recover [--state PATH]`, default `/run/backup-system/docker-running.list`.

1. Take `flock` on `/run/backup-system/docker-recover.lock`, **waiting** rather than failing,
   so overlapping invocations serialize instead of one silently skipping.
2. No state file → log `DOCKER_NO_PENDING_STATE` and exit `0`. This is the idempotency
   requirement (success criterion 3) and the normal `ExecStopPost` case after the finalizer
   already recovered.
3. Unreadable/corrupt state → exit `1` with `DOCKER_STATE_UNREADABLE`. Do not delete it.
4. Empty container list → exit `0` (nothing was running).
5. For each captured container, classify: gone (`DOCKER_CONTAINER_MISSING`), already running
   (nothing to do — makes re-invocation harmless), or needs starting.
6. Start all that need starting in one `docker start "${ids[@]}"` call (D-32). No ordering.
7. Wait `DOCKER_START_SETTLE_SECONDS`, then `docker inspect` each. Running → success. Not
   running → `DOCKER_CONTAINER_EXITED_AFTER_START` (D-33). `docker start` exiting 0 is not
   accepted as proof.
8. Retry pass over **only** the still-down containers: `DOCKER_RESTORE_ATTEMPTS` attempts with
   `DOCKER_RESTORE_BACKOFF` intervals, emitting the Phase 1 retry marker into the module log
   (D-35, D-36). This retry pass is deliberately also the fix for containers that died because
   a dependency was not up yet, which is why start ordering is unmanaged.
9. Report:
   - as a module (`$MODULE_ISSUES_FILE` set): write reason/summary/issues via the contract
   - standalone (`ExecStopPost`): write directly into `<run_dir>/result.json` using
     `lib/state.sh`, so a systemd-killed run still produces truthful state
10. Delete the state file only when every captured container is running or genuinely gone
    (D-29). If any remain down, keep the file, log `DOCKER_RESTORE_INCOMPLETE`, and exit
    non-zero. Staleness is bounded because the next run's capture overwrites it.

`modules/docker-start.sh` is a thin `--finalizer` wrapper that execs `bin/docker-recover`,
so the module path and the systemd path cannot drift apart.

### 4.5 Pipeline registration (`bin/backup-run`)

```
docker-stop                                   (real)
snapshot-placeholder  --depends docker-stop   (fixture; becomes rsync in Phase 3)
docker-start          --finalizer             (real, always runs)
report-placeholder    --finalizer             (fixture; becomes email in Phase 5)
```

`docker-start` as a finalizer is the concrete fix for the reported production failure: today
the tar.gz timeout prevents the container start and the cloud copy from happening at all.

Because `docker-stop` only ever returns `SUCCESS` or `WARNING` (D-44), the snapshot is never
skipped on account of a stop problem. The degradation surfaces as a `WARNING` on the run and as
named containers in `issues[]`, not as a missing backup.

### 4.6 systemd unit (`systemd/backup.service`)

```ini
ExecStart=/opt/backup-system/bin/backup-run
ExecStopPost=/opt/backup-system/bin/docker-recover --state /run/backup-system/docker-running.list
TimeoutStartSec=6h
TimeoutStopSec=10min
KillMode=control-group
```

`TimeoutStartSec=7200` is what currently kills the run at two hours, so it goes to 6h.
`[Install]`/boot-enablement is untouched (D-43, SCH-01 in Phase 5). The production server keeps
running its installed V2 copy until an explicit deployment.

`ExecStopPost` must succeed even with no pending state, which step 2 of §4.4 guarantees;
otherwise systemd would report every clean run as failed.

### 4.7 Configuration (`config/backup.conf.example`)

| Variable | Default | Purpose |
|---|---|---|
| `DOCKER_STOP_TIMEOUT` | 10 | graceful stop timeout before kill escalation (name kept from V2) |
| `DOCKER_START_SETTLE_SECONDS` | 10 | wait before judging whether a started container stayed up |
| `DOCKER_RESTORE_ATTEMPTS` | 3 | total start attempts per container |
| `DOCKER_RESTORE_BACKOFF` | `5 15 30` | seconds between attempts |

### 4.8 The `docker` stub (`tests/fixtures/docker-stub/docker`)

Prepended to `PATH` in bats. Reads container state from `$DOCKER_STUB_STATE`
(`id name running behavior` per line) and supports `info`, `ps`, `inspect`, `stop`, `kill`,
`start`. `DOCKER_STUB_DAEMON_DOWN=1` makes every call fail like an unreachable daemon.

Behaviors needed to cover the hard cases deterministically:

| Behavior | Simulates |
|---|---|
| `normal` | stops and starts cleanly |
| `refuse_stop` | ignores `stop`, only `kill` works |
| `refuse_stop_and_kill` | survives `kill` (forces `DOCKER_STOP_FAILED`) |
| `die_after_start` | reports running immediately, exited once settled |
| `die_once` | dies on first start, stays up on retry (dependency-timing case) |
| `fail_start` | `docker start` returns non-zero |
| `vanish_after_stop` | disappears entirely (`DOCKER_CONTAINER_MISSING`) |

## 5. Task Breakdown

1. **`lib/runner.sh`** — add `MODULE_ISSUES_FILE` to the module contract with JSON validation.
2. **`lib/reason-codes.sh`** — register the `DOCKER_*` codes listed in §6.
3. **`tests/fixtures/docker-stub/docker`** — build the stub first, so every later step is testable.
4. **`lib/docker.sh`** — `docker_daemon_available`, `docker_capture_running`,
   `docker_write_state`, `docker_read_state`, `docker_stop_captured`,
   `docker_container_running`, `docker_start_containers`, `docker_clear_state`.
5. **`modules/docker-stop.sh`** — §4.3 flow.
6. **`bin/docker-recover`** — §4.4 flow, both invocation modes.
7. **`modules/docker-start.sh`** — finalizer wrapper.
8. **`bin/backup-run`** — pipeline per §4.5.
9. **`systemd/backup.service`** + **`config/backup.conf.example`**.
10. **bats suites** — `docker-stop.bats`, `docker-recover.bats`, `docker-lifecycle.bats`.
11. **`tests/real-docker-check.sh`** — non-destructive, `bkptest-*` containers only.
12. **`tests/real-docker-fullhost.sh`** — destructive whole-host run, opt-in, with an
    unconditional recovery attempt at the end (D-41a).
13. **README** — document the new config keys and how to run each test tier.

## 6. Reason codes added

`DOCKER_DAEMON_UNAVAILABLE`, `DOCKER_NO_CONTAINERS_RUNNING`, `DOCKER_CAPTURE_FAILED`,
`DOCKER_STOP_ESCALATED_TO_KILL`, `DOCKER_STOP_STILL_RUNNING`, `DOCKER_CONTAINER_MISSING`,
`DOCKER_START_FAILED`, `DOCKER_CONTAINER_EXITED_AFTER_START`, `DOCKER_RESTORE_INCOMPLETE`,
`DOCKER_NO_PENDING_STATE`, `DOCKER_STATE_UNREADABLE`.

## 7. Verification Plan

Stub-based (`bats tests/`, runs anywhere, deterministic):

- capture records exactly the running set; a pre-stopped container is absent from it
- **a container stopped before the backup is never started by recovery** (success criterion 2, DOCK-03)
- daemon down → WARNING, pipeline continues, recovery is a clean no-op
- clean stop → SUCCESS; `refuse_stop` → WARNING + kill escalation, named in `issues[]`
- `refuse_stop_and_kill` → WARNING `DOCKER_STOP_STILL_RUNNING`, **and the snapshot still runs**
  (D-44); the run aggregate is WARNING, never a silent SUCCESS
- `docker-recover` with no state file exits 0 (criterion 3)
- running twice in a row is harmless; the second run starts nothing
- `die_after_start` → reported failed, never success
- `die_once` → succeeds on retry, retry marker present in the module log
- one permanently failed container does not prevent the others from starting (DOCK-06)
- state file removed on full recovery, kept on incomplete recovery
- finalizer runs after the snapshot placeholder FAILS (DOCK-04/05)
- `SIGTERM` mid-snapshot → containers restored (TEST-02)
- simulated systemd stop → standalone `docker-recover` restores and updates `result.json`

Real Docker on the test VPS:

- `tests/real-docker-check.sh`: create `bkptest-a/b/c`, stop one deliberately beforehand,
  run the real flow, assert the two that were running come back and the pre-stopped one stays
  stopped. This is the DOCK-03 proof against a real daemon.
- `tests/real-docker-fullhost.sh`: unfiltered capture across the whole host, per D-40. Expect
  brief disruption of Chatwoot and the other stacks; ends with an unconditional recovery
  attempt and prints a before/after container comparison.
- `systemd-analyze verify systemd/backup.service`, plus a real `systemctl start` / `systemctl
  stop` cycle on the VPS using a test unit without the `rclone-onedrive@` dependency (that
  unit does not exist there), to prove `ExecStopPost` fires on stop.

Also: `shellcheck` clean on all new files, and `git diff` confirming `backup-orchestrator.sh`,
`lib/common.sh`, and `services/` are untouched.

## 8. Resolved Open Item

Whether a hard stop failure should skip the snapshot was raised and **resolved: proceed with the
snapshot regardless** (D-44). The stop module therefore never returns `FAILED`; it degrades to
`WARNING` and records which containers had to be killed and which were still running. The run
aggregate becomes `WARNING`, so the outcome is never presented as a clean success, but a stop
problem never costs the day's backup.

---

*Plan created: 2026-07-25*
*Next: implement tasks 1-13 in order, then run the verification tiers in §7.*

---

## 9. Execution Outcome (2026-07-26)

**Status: complete and verified on a real Linux host with real Docker and real systemd.**

- 75/75 bats tests pass (31 from Phase 1, 44 added here).
- `shellcheck` clean on every Phase 1 and Phase 2 file.
- `tests/real-docker-check.sh`: 9/9 against a real daemon, including the DOCK-03 proof that a container stopped before the backup is still stopped afterwards.
- Real `systemctl stop` mid-run: all 19 of the host's containers restored by `ExecStopPost`, capture state cleared, `docker_status: SUCCESS`. Success criterion 5 proven against systemd rather than simulated.
- V2 untouched: `git diff` empty for `backup-orchestrator.sh`, `lib/common.sh`, `services/`, `report-generator.sh`.

### Defects found during validation

Eight, all from execution rather than review. The four most consequential:

1. **Recovery skipped containers that were still shutting down.** A container mid-shutdown reports `Running=true`, so the one-shot classification treated it as healthy, skipped it, and it stayed down while recovery reported success. Left 4 of 19 containers down on the first real systemd test. Fixed by recomputing the down set every attempt over the whole captured set (D-45) and always settling before the verdict (D-46).
2. **Docker recovery completed successfully but was recorded as FAILED.** Inside a signal handler, bash's `wait` returns a signal-derived code, so a finalizer that finished its work cleanly still looked like a failure. The report would have cried wolf on every `systemctl stop`. Fixed with the `$MODULE_STATUS_FILE` contract (D-47).
3. **An interrupted module was left at `RUNNING` forever** when systemd's control-group kill killed the child before the trap handler ran (D-49).
4. **`bats tests/` stopped every container on the host** once the real stop module was wired into `bin/backup-run`. A routine test run must never do that (D-52).

Also fixed: finalizers were interruptible by a repeated signal (D-48), aggregates were left null on an interrupted run (D-50), the runner did not pass run context to module subprocesses (D-51), and the stub's `die_after_start` behaviour did not actually reproduce the crash-loop case it was written for.

### Not verified

Behaviour against the real backup server's disks, storage mounts, and production credentials. The validation host is a generic Ubuntu VPS; per D-20 the server-specific checks belong to later phases.
