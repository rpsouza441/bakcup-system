# Phase 1: Foundation Runner and State - Plan

**Created:** 2026-07-21
**Status:** Ready for implementation
**Requirements covered:** RUN-01, RUN-02, RUN-03, RUN-04, RUN-05, TEST-01

> Inputs: `01-CONTEXT.md` (decisions D-01..D-22), `01-DISCUSSION-LOG.md` (tooling decisions),
> `PLANO_BACKUP_V3.md` §3, §11, §12, `.planning/codebase/ARCHITECTURE.md`, `.planning/codebase/V3_GAP_MAP.md`.

---

## 1. Phase Goal (recap)

Build the V3 execution skeleton — entry point, run IDs, atomic JSON state, per-module logs,
dependency-aware execution, mandatory finalizers, aggregate status, `flock` — without porting
any real backup behavior. No production Docker/rsync/OneDrive logic changes in this phase.

## 2. Success Criteria (from ROADMAP.md, verbatim contract)

1. A stable V3 entry point can create a run ID, run directory, module log directory, and `result.json`.
2. A runner can mark modules as `SUCCESS`, `WARNING`, `FAILED`, or `SKIPPED`.
3. Dependency handling is demonstrated with fake/test modules.
4. `flock` rejects concurrent runs.
5. Tests verify failure does not prevent finalizers.

## 3. Deliverables / File Map

```
bin/backup-run              # stable V3 entry point (self-test pipeline of fake modules)
lib/state.sh                # result.json lifecycle: init, atomic transitions, reason-code catalog
lib/logging.sh              # orchestrator.log + per-module log writers, enum-coded system events
lib/runner.sh               # register_module, dependency resolution, SKIPPED propagation,
                             #   finalizer contract, aggregate status
lib/reason-codes.sh         # central reason-code catalog + validation, <MODULE>_UNKNOWN_ERROR fallback
tests/test_helper/common.bash   # bats setup/teardown, temp dirs, fixture loader
tests/fixtures/modules/*.sh      # fake modules: succeed, fail, warn, slow, depends-on-X
tests/state.bats
tests/logging.bats
tests/runner.bats
tests/integration.bats      # end-to-end: run bin/backup-run in self-test mode
```

`lib/common.sh` (V2) is left untouched. `modules/` stays empty — created in later phases.

## 4. Design Details

### 4.1 Path layout (env-overridable for WSL/test isolation)

| Purpose | Default (production) | Override var |
|---|---|---|
| Durable run state | `/var/lib/backup-system/runs/<run-id>/result.json` | `BACKUP_STATE_DIR` |
| Run/module logs | `/var/log/backup-system/runs/<run-id>/` | `BACKUP_LOG_DIR` |
| Locks/runtime | `/run/backup-system/` | `BACKUP_RUNTIME_DIR` |
| `latest` pointer | `/var/lib/backup-system/latest -> <run-id>` | derived from `BACKUP_STATE_DIR` |

Libraries must read these as `${BACKUP_STATE_DIR:-/var/lib/backup-system}` etc. so bats tests point
them at a temp dir instead of requiring root paths. This is required for D-20 (WSL-first validation).

### 4.2 Run ID format

`YYYYMMDDTHHMMSS%z` (e.g. `20260721T140000-0300`) — sortable, filesystem-safe (no colons), unique
per second. Collision guard: if the target run dir already exists, append `-N`.

### 4.3 `result.json` schema (schema_version: 1)

```json
{
  "schema_version": 1,
  "run_id": "20260721T140000-0300",
  "pid": 1234,
  "status": "RUNNING",
  "started_at": "2026-07-21T14:00:00-03:00",
  "finished_at": null,
  "modules": {
    "<module-name>": {
      "name": "<module-name>",
      "status": "PENDING",
      "started_at": null,
      "finished_at": null,
      "duration_seconds": null,
      "exit_code": null,
      "reason_code": null,
      "issues": [],
      "summary": null,
      "log_file": "modules/<module-name>.log",
      "artifacts": [],
      "attempt": 1
    }
  },
  "aggregate": {
    "backup_status": null,
    "docker_status": null
  }
}
```

- `status` (run-level) and per-module `status` both use the enum: `PENDING | RUNNING | SUCCESS | WARNING | FAILED | SKIPPED`.
- `aggregate.backup_status` / `aggregate.docker_status` implement D-06's two-dimension contract.
  Phase 1 only wires the fields and the computation function; real Docker semantics land in Phase 2.
- `issues[]` items: `{ "code": "...", "context": "..." }` (D-11).

### 4.4 Atomic writes (`lib/state.sh`)

```bash
state_write() {
    local run_dir="$1" jq_filter="$2"
    local target="$run_dir/result.json"
    local tmp="${target}.tmp.$$"
    jq "$jq_filter" "$target" > "$tmp" && mv -f "$tmp" "$target"
}
```

Every lifecycle call (`module_set_running`, `module_set_result`, `run_set_status`) goes through
`state_write`, satisfying D-13. Stale `*.tmp.$$` files from a crashed writer are harmless (unique
per PID) and are swept by a `cleanup_stale_tmp` helper called at run init.

### 4.5 Reason-code catalog (`lib/reason-codes.sh`)

- Flat catalog as a Bash associative array or newline list: `MODULE_PREFIX_REASON` -> human description.
- `validate_reason_code MODULE CODE`: returns the code if present in catalog for that module prefix,
  otherwise returns `<MODULE>_UNKNOWN_ERROR` and logs a WARN event (D-10).
- Phase 1 only needs generic/test codes (e.g. `FAKE_EXIT_NONZERO`, `DEPENDENCY_FAILED`,
  `RUN_LOCK_HELD`). Real module codes (`RSYNC_EXIT_NONZERO`, etc.) are added when those modules
  are ported in later phases — the catalog is designed to grow, not to be finished now.

### 4.6 Logging (`lib/logging.sh`)

- `log_orchestrator LEVEL CODE "message"` → appends to `orchestrator.log`: lifecycle events only
  (module start/finish/status, run start/finish, lock acquired/rejected).
- `log_module MODULE LEVEL CODE "message"` → appends structured line to `modules/<module>.log`.
- Module subprocess stdout/stderr are redirected (`>>`) directly into the same module log file by
  the runner, interleaved with structured lines — satisfies D-14/D-16 (raw tool output unmodified,
  V3 messages carry timestamp/level/code).
- Retries append to the same log with an `--- attempt N (next retry in Ns) ---` marker (D-17).
- Line format: `[ISO8601][LEVEL][CODE] message`.

### 4.7 Runner (`lib/runner.sh`)

Registration API (module registry is inline in `bin/backup-run`, per discussion decision):

```bash
register_module <name> [--depends "<name> <name> ..."] [--finalizer] [--allow-fail]
run_pipeline
```

Execution algorithm:

1. Topologically order registered modules by `--depends`.
2. For each non-finalizer module in order:
   - If any dependency is `FAILED` or `SKIPPED` → mark this module `SKIPPED` with
     `reason_code=DEPENDENCY_FAILED`, `issues[0].context` naming the failed dependency (D-02). Do not execute it.
   - Otherwise run it as a subprocess (`bash "$module_script"`), capture real exit code,
     write `RUNNING` before execution and final status after (D-13).
   - A module's own failure never aborts the loop (D-01/D-03 style isolation); only its
     direct dependents are skipped.
3. After all non-finalizer modules (regardless of outcomes), run every `--finalizer` module,
   in registration order, unconditionally (D-07). Finalizer failure is recorded but never
   removes another finalizer from running.
4. A `trap ... EXIT INT TERM HUP` installed by `bin/backup-run` calls the finalizer stage if the
   process is interrupted mid-pipeline, idempotently (guarded so finalizers already marked
   `SUCCESS`/`FAILED` for this run are not re-invoked, only pending ones are attempted).
5. Compute aggregate run `status`:
   - `FAILED` if any required (non-`--allow-fail`) non-finalizer module is `FAILED`.
   - `WARNING` if all required modules are `SUCCESS`/`WARNING`/`SKIPPED` but at least one is `WARNING` or an allow-fail module `FAILED`.
   - `SUCCESS` otherwise.
   - This is the generic run-level status; the two-dimension `backup_status`/`docker_status`
     split (D-06) is a thin aggregate computed the same way per finalizer group, wired now,
     populated meaningfully once Phase 2 lands real Docker modules.

### 4.8 Lock (`bin/backup-run`)

```bash
exec 9>"${BACKUP_RUNTIME_DIR:-/run/backup-system}/backup.lock"
if ! flock -n 9; then
    log_orchestrator ERROR RUN_LOCK_HELD "Another run holds the lock"
    exit 1
fi
```

FD 9 stays open for the process lifetime; kernel releases the lock on any process death
(crash, `kill -9`, OOM), removing the V2 stale-PID-file failure mode (D-20/D-21 groundwork).

### 4.9 `bin/backup-run` self-test pipeline

Since real modules don't exist yet, Phase 1's entry point registers a small demo pipeline built
from `tests/fixtures/modules/*.sh` so the full contract is exercised end-to-end by a human
operator, not only by bats:

```
fake-preflight               (succeeds)
fake-storage   --depends fake-preflight
fake-rsync     --depends fake-storage       (fails, to prove isolation/skip)
fake-archive   --depends fake-rsync         (expected SKIPPED)
fake-docker-recover  --finalizer            (always runs)
fake-email           --finalizer            (always runs)
```

Invoking `bin/backup-run` produces a real `result.json` showing `fake-rsync=FAILED`,
`fake-archive=SKIPPED/DEPENDENCY_FAILED`, both finalizers `SUCCESS`, run status `WARNING` or
`FAILED` per the rule in 4.7. This satisfies success criterion 3 with a runnable artifact, while
`tests/*.bats` cover the same contract plus edge cases (signals, retries, concurrent lock) formally.

## 5. Task Breakdown

1. **Scaffold directories** — `bin/`, `lib/`, `tests/test_helper/`, `tests/fixtures/modules/`.
2. **`lib/reason-codes.sh`** — catalog + `validate_reason_code`. Unit-tested in isolation.
3. **`lib/logging.sh`** — `log_orchestrator`, `log_module`, ISO8601 timestamps, log dir creation.
4. **`lib/state.sh`** — `state_init_run`, `state_write` (atomic), `module_set_running`,
   `module_set_result`, `run_set_status`, `cleanup_stale_tmp`. Depends on `jq` (validated via a
   `require_cmd jq` preflight check called at the top of `bin/backup-run`).
5. **`lib/runner.sh`** — `register_module`, dependency graph, execution loop, finalizer stage,
   trap wiring, aggregate status computation. Depends on state.sh + logging.sh.
6. **`bin/backup-run`** — sources libs, acquires `flock`, calls `state_init_run`, registers the
   fixture pipeline, calls `run_pipeline`, prints run ID and final status, exits with aggregate
   exit code (0 success/warning, 1 failed).
7. **Fixture modules** (`tests/fixtures/modules/`) — minimal scripts: `succeed.sh`, `fail.sh`,
   `warn.sh`, `slow.sh` (sleeps, for signal tests), parameterizable via env vars so bats can reuse
   them instead of writing bespoke scripts per test.
8. **Bats test suite**:
   - `state.bats`: init creates valid schema; atomic write survives concurrent-ish calls; unknown
     reason code falls back to `<MODULE>_UNKNOWN_ERROR`.
   - `logging.bats`: orchestrator log gets lifecycle-only lines; module log gets raw + structured
     interleaved; retry marker appended, not new file.
   - `runner.bats`: independent module failure doesn't block sibling modules (D-01); dependent
     module becomes `SKIPPED`/`DEPENDENCY_FAILED` (D-02); finalizers run after a `FAILED` module
     (TEST-01/D-07); finalizers run after `SIGTERM` sent to a `slow` module (trap contract).
   - `integration.bats`: runs `bin/backup-run` as a subprocess end-to-end; asserts `result.json`
     content matches the fixture pipeline expectations from §4.9; runs it twice concurrently and
     asserts the second invocation is rejected by `flock` (success criterion 4).
9. **README note** (short) — how to run `bats tests/` under WSL, and `jq`/`bats-core` as new
   prerequisites, without rewriting the whole README (out of scope for this phase).

## 6. Out of Scope (explicit reminders)

- No real Docker capture/stop/start (Phase 2).
- No real storage/SMART/rsync/preflight modules (Phase 3).
- No archive/OneDrive logic (Phase 4).
- No email/report/scheduling changes (Phase 5).
- No installer/rollback/power-cycle (Phase 6).
- `backup-orchestrator.sh` (V2) is not modified or removed.

## 7. Verification Plan

- `bats tests/` passes locally under WSL (all four `.bats` files).
- Manual run: `./bin/backup-run` produces `result.json` matching §4.9 expectations; second
  concurrent invocation exits non-zero with `RUN_LOCK_HELD`.
- `shellcheck` run against `bin/backup-run`, `lib/*.sh`, `tests/fixtures/modules/*.sh` (informational
  for Phase 1; not yet a hard CI gate since no CI exists in the repo).
- Confirm no changes to `backup-orchestrator.sh`, `services/*.sh`, `lib/common.sh`, `systemd/*`.

## 8. Open Items for Agent Discretion (per D- list, unchanged)

- Exact backoff schedule/retry count for finalizer retries (bounded, configurable, logged).
- Bats installation method (submodule vs. system package) — pick whichever is simplest to run
  under WSL without sudo; document the choice in the README note.
- Internal associative-array vs. flat-file layout for the reason-code catalog.

---

*Plan created: 2026-07-21*
*Next: implement tasks in order 1-9, then run verification in §7.*
