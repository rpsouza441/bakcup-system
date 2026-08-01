# Phase 3: Local Backup Flow - Plan

**Created:** 2026-07-26
**Status:** Ready for implementation
**Requirements covered:** LOCAL-01, LOCAL-02, LOCAL-03, LOCAL-04, LOCAL-05

> Inputs: `03-CONTEXT.md` (decisions D-53..D-74), `03-DISCUSSION-LOG.md`,
> `PLANO_BACKUP_V3.md` §4, §4.1, §6.2, §11, §13, §15, the V2 scripts being ported
> (`services/rsync-backup.sh`, `services/storage-mounts.sh`, `services/smart-check.sh`,
> `services/cleanup.sh`, `lib/common.sh`), and the Phase 1/2 module contract.

---

## 1. Phase Goal (recap)

Port preflight, storage mounting, SMART, preventive cleanup, and the rsync snapshot into the
runner, with real exit codes and structured results. Docker is restored immediately after
rsync instead of at the end of the run.

## 2. Success Criteria (from ROADMAP.md, verbatim contract)

1. Preflight validates required tools, config, paths, and plausible time.
2. Storage and SMART modules write structured results.
3. Rsync runs without `--progress` and records exit code/stats.
4. Docker is restored immediately after rsync.
5. Archive/cloud modules are skipped when rsync fails.

## 3. Deliverables / File Map

```
lib/config.sh                  # V3 config loader; never exits on missing config
lib/disk.sh                    # df free space, mountpoint guard, size helpers (all bounded)
modules/preflight.sh           # commands, config, paths, clock
modules/storage.sh             # UUID -> fsck -> mount, per-disk structured results
modules/smart.sh               # per-device SMART, never FAILED, no dependents
modules/cleanup-pre.sh         # space-driven preventive cleanup, never the last backup
modules/rsync.sh               # the snapshot
lib/reason-codes.sh            # MODIFIED: PREFLIGHT_*, STORAGE_*, SMART_*, CLEANUP_*, RSYNC_*
bin/backup-run                 # MODIFIED: real pipeline per section 4.9
config/backup.conf.example     # MODIFIED: MIN_FREE_GB, NTP_WAIT_SECONDS, rsync options
tests/fixtures/bin-stub/       # smartctl, blkid, mount, mountpoint, fsck.ext4, timedatectl, rsync
tests/preflight.bats
tests/storage.bats
tests/smart.bats
tests/cleanup-pre.bats
tests/rsync.bats
tests/local-flow.bats          # pipeline-level: skip propagation, downtime window
```

`services/*.sh`, `backup-orchestrator.sh`, and `lib/common.sh` stay untouched.

## 4. Design Details

### 4.1 Config loader (`lib/config.sh`)

Resolution order (D-70): `$BACKUP_CONFIG`, then `/etc/backup-system/backup.conf`, then the
repo's `config/backup.conf`. `config_load` records which file was used and returns non-zero
when none exists; it never calls `exit` (D-71), unlike `lib/common.sh`. Modules source it and
`preflight` is the module that turns a missing config into a structured failure.

Only variables the V3 modules actually read are documented as required, so an incomplete V2
config produces a precise preflight complaint rather than a vague failure later.

### 4.2 Preflight (`modules/preflight.sh`) - LOCAL-03

Four checks, each contributing `issues[]` entries:

1. **Commands.** Required: `rsync`, `jq`, `flock`, `df`, `mountpoint`, `blkid`, `mount`,
   `fsck.ext4`, `date`. Optional (missing → WARNING only): `smartctl`, `docker`. `docker` is
   optional here because `docker-stop` already treats an unreachable daemon as "nothing
   running" (D-38); preflight should not duplicate that judgement.
2. **Config.** Loaded and the required keys present and non-empty.
3. **Paths.** `DATA_SOURCE` exists and is readable. `DATA_DEST`'s parent is a real mount point.
4. **Clock** (D-73). `timedatectl show -p NTPSynchronized --value`; if not synchronised, poll up
   to `NTP_WAIT_SECONDS` (default 120). Then sanity-check the year is within 2025..2100, which
   catches an RTC reset to 1970 or 2000 - the failure mode this server has actually shown.

Status: any required command, config, or path problem → `FAILED`. Clock still invalid after the
wait → `FAILED`, so no artifact is ever named with an absurd date. Optional tools missing →
`WARNING`. Everything fine → `SUCCESS`.

Because everything downstream depends on `preflight`, a `FAILED` here skips storage, snapshot,
and (in Phase 4) the artifacts, while Docker recovery and the report still run.

### 4.3 Storage (`modules/storage.sh`) - LOCAL-01

Per entry in `STORAGES` (`UUID:MOUNT_POINT:LABEL:CRITICAL`):

1. Wait for the UUID to appear, reusing V2's bounded retry (`UUID_CHECK_ATTEMPTS`/`INTERVAL`).
2. If already mounted, skip to verification.
3. Otherwise run `fsck.ext4 -y` and **classify its exit code** (D-59) instead of discarding it:

   | code | meaning | recorded as |
   |---|---|---|
   | 0 | clean | info |
   | 1 | errors corrected | `STORAGE_FSCK_REPAIRED` (WARNING) |
   | 2 | corrected, reboot advised | `STORAGE_FSCK_REBOOT_ADVISED` (WARNING) |
   | 4 | **uncorrected errors remain** | `STORAGE_FSCK_UNCORRECTED` (WARNING) |
   | >=8 | operational failure | `STORAGE_FSCK_FAILED` (WARNING) |

   Code 4 is the "this disk is failing" signal. With disks that cannot currently be replaced
   (D-58), getting it into the daily report instead of a log file is the point.
4. `mount UUID=... <mount_point>`, then verify with `mountpoint -q` and a bounded `ls`.

**Destination identification.** The entry whose mount point is a path prefix of `DATA_DEST` is
the destination storage. Module status is `FAILED` only if that one is unusable (D-61); any
other storage failing is a `WARNING` with its own `issues[]` entry. fsck's outcome alone never
decides the module status (D-60) - only whether the filesystem mounted.

### 4.4 SMART (`modules/smart.sh`) - LOCAL-02

Reuses V2's `smartctl --scan` walk and its separate NVMe versus SATA/SAS attribute extraction,
which is the genuinely valuable part of `services/smart-check.sh`. The change is the output:
one structured `issues[]` entry per device with alerts, carrying serial/device and the specific
attribute values, instead of a text report meant to be parsed later (D-69).

Never returns `FAILED` and has no dependents (D-68): it must not be able to stop the backup.
Devices with alerts → `WARNING`. `smartctl` absent → `WARNING`, not a failure.

Runs before `docker-stop` (D-67) so its runtime never counts as container downtime.

### 4.5 Preventive cleanup (`modules/cleanup-pre.sh`)

Only the space-driven, pre-snapshot part of V2's cleanup; TAR and remote retention stay in
Phase 4.

1. Read free space on `DATA_DEST` with `df` (D-62). Above `MIN_FREE_GB` → `SUCCESS`, nothing done.
2. Below the threshold, remove **dated incremental folders only**, oldest first, until the
   threshold is met.
3. Hard guardrails (D-64):
   - `$DATA_DEST/Atual` is never touched. It is the primary mirror; deleting it would destroy
     the restore path.
   - At least `CLEANUP_MIN_KEEP_DAILY` (default 2) dated folders are always kept.
   - Every removal is recorded as an `issues[]` entry, per `PLANO_BACKUP_V3.md` §8.3.
4. Still below the threshold after cleaning → `WARNING`, not `FAILED`. The snapshot then either
   succeeds or fails on its own merits and reports honestly; refusing to try would guarantee no
   backup.

### 4.6 Rsync (`modules/rsync.sh`) - LOCAL-04, LOCAL-05

**Mount guard first.** `mountpoint -q` on `DATA_DEST`'s mount before anything else, and abort
with `RSYNC_DEST_NOT_MOUNTED` if it fails. Writing into an unmounted mount point silently fills
the root filesystem, which is a worse outcome than a missed backup. `storage` already checks
this, but the guard is cheap and the consequence of getting it wrong is severe.

**Options.** Starting from V2 and changing only what the phase requires:

| V2 | V3 | why |
|---|---|---|
| `--progress` | *removed* | bloated the log in a non-interactive service (D-56, §11) |
| `-v` | *removed* | per-file detail belongs in `--log-file`, not duplicated to stdout |
| (none) | `--stats` | machine-readable totals instead of `grep -c` line counting |
| `--compress` | *removed* | pure CPU cost on a local disk-to-disk copy |
| `--backup-dir=$DEST/$(date +%d)` | `--backup-dir=$DEST/$(date +%F)` | legible during restore (D-65) |
| `--ignore-errors` | *removed* | restores rsync's own interlock against deleting when I/O errors occurred (D-75) |
| `--force --delete --delete-excluded -a --no-o --no-g` | unchanged | preserve current semantics |
| `--log-file=$LOG_DIR/rsync_*.log` | `--log-file=<run_log_dir>/modules/rsync-transfer.log` | lives with the run, recorded in `artifacts[]` |

**Outcome classification (D-53, D-54).** From the real exit code, never from a text search:

| exit | meaning | status | reason code |
|---|---|---|---|
| 0 | complete | `SUCCESS` | - |
| 24 | source files vanished mid-transfer | `WARNING` | `RSYNC_SOURCE_VANISHED` |
| 23 | partial transfer, snapshot still usable | `WARNING` | `RSYNC_PARTIAL_TRANSFER` |
| 25 | `--max-delete` limit hit | `WARNING` | `RSYNC_MAX_DELETE_REACHED` |
| other non-zero | real failure | `FAILED` | `RSYNC_EXIT_NONZERO` |

**Identifying what actually failed (D-55).** This is the substance of the fix. rsync's own
diagnostics are recognisable by their `rsync:` / `rsync error:` prefix and carry the offending
path in quotes:

```
rsync: [sender] read errors mapping "/srv/DATA/x/y.bin": Input/output error (5)
```

The module parses stderr for those lines, extracts the quoted paths, and records one
`issues[]` entry per affected file up to a cap (default 50, with a final entry noting how many
were truncated). Arbitrary text from the transfer log is never inspected, which is what made
V2 report failure for a file merely named `error.log`.

**Statistics** come from the `--stats` block (files transferred/deleted/created, bytes sent,
speedup) into `result.json`, not from counting log lines. No `du` on the source (D-62).

**Never deletes** anything itself (D-57).

### 4.7 Reason codes added

`PREFLIGHT_COMMAND_MISSING`, `PREFLIGHT_OPTIONAL_COMMAND_MISSING`, `PREFLIGHT_CONFIG_MISSING`,
`PREFLIGHT_CONFIG_INCOMPLETE`, `PREFLIGHT_PATH_MISSING`, `PREFLIGHT_DEST_NOT_MOUNTED`,
`PREFLIGHT_CLOCK_UNSYNCED`, `PREFLIGHT_CLOCK_IMPLAUSIBLE`,
`STORAGE_UUID_NOT_FOUND`, `STORAGE_FSCK_REPAIRED`, `STORAGE_FSCK_REBOOT_ADVISED`,
`STORAGE_FSCK_UNCORRECTED`, `STORAGE_FSCK_FAILED`, `STORAGE_MOUNT_FAILED`,
`STORAGE_DEST_UNAVAILABLE`, `STORAGE_VERIFY_FAILED`,
`SMART_TOOL_MISSING`, `SMART_DEVICE_ALERT`, `SMART_HEALTH_NOT_PASSED`, `SMART_SCAN_FAILED`,
`CLEANUP_FREED_SPACE`, `CLEANUP_REMOVED_DAILY`, `CLEANUP_STILL_LOW_SPACE`,
`CLEANUP_NOTHING_REMOVABLE`,
`RSYNC_DEST_NOT_MOUNTED`, `RSYNC_EXIT_NONZERO`, `RSYNC_PARTIAL_TRANSFER`,
`RSYNC_SOURCE_VANISHED`, `RSYNC_MAX_DELETE_REACHED`, `RSYNC_FILE_ERROR`,
`RSYNC_STATS_UNPARSEABLE`.

### 4.8 Configuration added

| Variable | Default | Purpose |
|---|---|---|
| `MIN_FREE_GB` | 50 | free-space floor on `DATA_DEST` (D-63: confirm against real capacity) |
| `CLEANUP_MIN_KEEP_DAILY` | 2 | dated folders never cleaned away |
| `NTP_WAIT_SECONDS` | 120 | bounded wait for clock synchronisation |
| `RSYNC_MAX_ISSUE_FILES` | 50 | cap on per-file issue entries |

### 4.9 Pipeline (`bin/backup-run`) - D-74

```
preflight
storage      --depends preflight
smart        --depends preflight
cleanup-pre  --depends storage
docker-stop  --depends storage
rsync        --depends docker-stop cleanup-pre
docker-start --finalizer
report-placeholder --finalizer      (becomes email in Phase 5)
```

`smart` has no dependents, so an alert never blocks anything. Containers are stopped as late as
possible and `docker-start` restores them as soon as rsync returns, which is what keeps the
downtime window around the snapshot only (criterion 4).

Criterion 5 needs no new mechanism: Phase 4's archive module will simply declare
`--depends rsync`, and the runner's existing rule turns a failed rsync into a `SKIPPED` archive.

## 5. Task Breakdown

1. `lib/config.sh` and the config additions.
2. `lib/disk.sh` (bounded `df`, `mountpoint` guard).
3. Reason codes from §4.7.
4. Command stubs (`tests/fixtures/bin-stub/`) - built before the modules so each is testable:
   `blkid`, `mount`, `mountpoint`, `fsck.ext4`, `smartctl`, `timedatectl`, `df`, and a scripted
   `rsync` for the exit-code matrix.
5. `modules/preflight.sh` + `tests/preflight.bats`.
6. `modules/storage.sh` + `tests/storage.bats`.
7. `modules/smart.sh` + `tests/smart.bats`.
8. `modules/cleanup-pre.sh` + `tests/cleanup-pre.bats`.
9. `modules/rsync.sh` + `tests/rsync.bats`.
10. `bin/backup-run` pipeline.
11. `tests/local-flow.bats` (pipeline-level).
12. README and config example updates.
13. Verification on the test VPS per §7.

## 6. Out of Scope

- TAR/archive, SHA-256, OneDrive upload, remote verification, TAR and remote retention (Phase 4).
- Report content, email, spool, timers (Phase 5).
- Installer, rollback, `rtcwake` (Phase 6).
- Database quiescing or per-stack handling (`STACK-01`).

## 7. Verification Plan

Stub-based (`bats tests/`, deterministic, touches no real disk or daemon):

- preflight: each missing required command → FAILED with the right code; optional missing →
  WARNING; unsynced clock → waits then FAILED; year 1970 → `PREFLIGHT_CLOCK_IMPLAUSIBLE`
- storage: fsck exit 1/2/4/8 each produce their distinct code and a WARNING, and **the module
  still mounts and succeeds** - proving fsck alone never decides the outcome (D-60)
- storage: non-destination disk failing → WARNING, snapshot proceeds; destination disk failing →
  FAILED → rsync SKIPPED
- smart: alerts → WARNING with per-device issues; `smartctl` missing → WARNING; nothing depends
  on it, so a SMART alert never changes another module's status
- cleanup-pre: below threshold removes oldest dated folders only; **never removes `Atual`**;
  honours `CLEANUP_MIN_KEEP_DAILY`; unable to free enough → WARNING not FAILED
- rsync: exit 0/23/24/25/other each map to the documented status and code
- rsync: **a file literally named `error.log` in the source does not cause a failure** - the
  V2 regression test
- rsync: stderr with two unreadable paths produces two named `issues[]` entries
- rsync: issue cap respected with a truncation note
- rsync: `--stats` parsed into `result.json`
- rsync: unmounted destination → immediate `RSYNC_DEST_NOT_MOUNTED`, nothing written
- pipeline: preflight FAILED skips storage/cleanup/rsync while `docker-start` still runs
- pipeline: `docker-start` begins immediately after rsync returns, with no other module in
  between (criterion 4, asserted from the orchestrator log ordering)

Real-environment on the test VPS:

- real `rsync` between temp directories: happy path, `--stats` parsing, `--backup-dir` dated
  folder creation, and a genuine exit 24 by deleting a file mid-transfer
- real `df`/`mountpoint` behaviour
- `shellcheck` clean on all new files; full suite green including the 75 existing tests
- `git diff` confirming `services/`, `backup-orchestrator.sh`, `lib/common.sh` untouched

Not verifiable off the server: real UUID mounting, real `fsck` on the degraded disks, and real
`smartctl` output for those specific drives. Per D-20 those belong to the server run, and the
plan must not claim them.

## 8. Resolved Open Item

**`--ignore-errors` combined with `--delete`: removed** (D-75).

The item was raised on the assumption that the degraded disks were on the source side, where a
read error could lead to the corresponding file being deleted from the backup. That premise was
wrong: the source disk is healthy and it is the backup destination disks that carry alerts, so
the scenario is unlikely.

It is still removed, on a cost asymmetry rather than on that scenario. `--ignore-errors` exists
only to disable rsync's own interlock, which by default declines to perform deletions when I/O
errors occurred. With a healthy source that interlock almost never fires, so keeping the flag
buys nothing; on the rare run where it does fire, removing the flag costs only that deletions
are postponed to the next clean run.

**What this correction does change** is where the attention belongs. With the destination as
the degraded side, the higher-order risk is write errors on the backup disk (surfacing as exit
23 or 11) and progressive filesystem damage there. That raises the practical value of two things
already in this plan: naming the affected files from rsync's own diagnostics (§4.6), and getting
`fsck` code 4 and SMART alerts for the destination disks into the daily report (§4.3, §4.4)
rather than leaving them in a log file (D-76).

---

*Plan created: 2026-07-26*
*Next: confirm §8, then implement tasks 1-13 and run the verification tiers in §7.*

---

## 9. Execution Outcome (2026-07-26)

**Status: complete and verified on a real Linux host.**

- 142/142 bats tests pass (75 from Phases 1-2, 67 added here).
- `shellcheck` clean on every V3 file.
- Real `rsync` validated end to end against a genuine bind mount, not only against the stub:
  statistics parsed from real rsync output into `metrics`, dated backup directory created,
  deletions propagated, and a source file named `error.log` copied with zero issues raised -
  the V2 regression confirmed fixed against the real tool.
- `tests/real-docker-check.sh` still 9/9, so Phase 2's guarantees did not regress.
- V2 untouched: `git diff` empty for `backup-orchestrator.sh`, `lib/common.sh`, `services/`,
  `report-generator.sh`.

### Defects found during validation

**`${#STORAGES[@]:-0}` is not valid substitution syntax.** It looks plausible and bash reports
"bad substitution", but the consequence was worse than a visible error: the enclosing `if` was
treated as false, so destination detection never ran at all. Every disk was therefore classified
as non-destination, meaning a failed backup disk would have been reported as a mere `WARNING` and
the snapshot would have been attempted against unmounted storage. This silently defeated D-61,
the central decision of the storage module. Found only because the tests asserted the
destination-failure path explicitly.

Four test-side defects, each worth noting because they were real gaps rather than cosmetic:

1. Overriding `$PATH` around a `run_module` call to simulate a missing command took `jq` away
   from the runner itself, not from the module under test. Replaced with a curated PATH plus
   direct module invocation.
2. The test helper exported `DATA_DEST`, so the module inherited it from the environment and the
   "missing required key" check could never fail. The assertion was passing for the wrong reason.
3. Stripping the stub directory from `$PATH` to use the real rsync also removed the `df` stub, so
   the destination mount guard correctly refused to run and the test failed for an unrelated
   reason. Only rsync is swapped now.
4. `integration.bats` and `docker-lifecycle.bats` still described the Phase 2 pipeline. Updating
   them was expected work, but it also meant `bin/backup-run` briefly had no end-to-end coverage.

### A real-world confirmation of DOCK-03

During validation the test host acquired a container named `content-collector-migrate-1` in
`Exited (0)` state - a one-shot database migration that had completed. This is exactly the case
V2 handles wrongly: `start_containers` runs `docker start $(docker ps -a -q)`, which would have
re-executed that migration as a side effect of taking a backup. V3 captures only running
containers, so it leaves it alone. The scenario was not constructed; it appeared on its own.

### Not verified

Real UUID mounting, real `fsck` behaviour on the degraded destination disks, and real `smartctl`
output for those specific drives. The validation host is a generic VPS with no spare disks, so
these paths were exercised against stubs only. Per D-20 they belong to the server run and are
not claimed as done. The `MIN_FREE_GB` default of 50 also still needs confirmation against the
real capacity of storage2 (D-63).
