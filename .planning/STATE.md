---
gsd_state_version: 1.0
milestone: v1.0
milestone_name: milestone
current_phase: Phase 6 - Power Cycle and Production Rollout
status: production_cutover_planned
last_updated: "2026-08-01T13:14:54-03:00"
progress:
  total_phases: 6
  completed_phases: 6
  total_plans: 7
  completed_plans: 7
  percent: 100
production_rollout:
  plan: 06-03
  status: planned
  automatic_cycles_required: 7
  automatic_cycles_completed: 0
---

# GSD State: Backup System V3

**Initialized:** 2026-07-14
**Status:** V3 implementation complete; production cutover planned but not started
**Current Phase:** Phase 6 - implementation and safe host verification complete

## Project Reference

See: `.planning/PROJECT.md` (updated 2026-07-14)

**Core value:** The backup run must never leave services in an unsafe state, and every reported backup result must reflect verified local and remote artifacts.
**Current focus:** Execute only after operator inputs and an explicit GO: `.planning/phases/06-power-cycle-and-production-rollout/06-03-PLAN.md`. It configures the chosen remote outside V3, captures rollback V2, installs V3 with timers off, validates cycle 0, enables only approved timers, and collects seven consecutive automatic cycles. The implementation progress above remains 100%; operational rollout is tracked separately.

Phase 6 implementation is complete. The following remains deliberately deferred to production deployment:

- **Disabling V2** (D-112 / user: "na implementacao do v3 vai ser necessario desativar o v2"). The repo units no longer boot-enable anything, but the live `backup.service` on the server is still V2's and still enabled.
- **`systemctl enable backup.timer` on the real host**, plus `backupctl apply-config` to set the operator's chosen hour.
- **The paths that have only ever run against stubs**: real UUID mounting, real `fsck` on the degraded destination disks, real `smartctl` output for those drives, the operator's configured rclone remote and a timed real upload (to replace the `UPLOAD_MAX_SECONDS=14400` guess), and a real SMTP send to the operator's inbox.
- **Rollback**, since V2 must stay recoverable until V3 has produced a few good runs.

### Quick Tasks Completed

| # | Description | Date | Commit | Directory |
|---|-------------|------|--------|-----------|
| 260801-h6m | Tornar destino rclone independente do provedor | 2026-08-01 | b152bee | [260801-h6m-tornar-destino-rclone-independente-do-pr](./quick/260801-h6m-tornar-destino-rclone-independente-do-pr/) |
| 260801-md4 | Tornar configuracao de mounts rclone independente do provedor | 2026-08-01 | a0326c7 | [260801-md4-tornar-configuracao-de-mounts-rclone-ind](./quick/260801-md4-tornar-configuracao-de-mounts-rclone-ind/) |

Last activity: 2026-08-01 - Completed quick task 260801-md4: Tornar configuracao de mounts rclone independente do provedor

## Verification Notes (Phase 6)

Verified on a disposable Ubuntu 24.04 VPS. **310/310 Bats tests pass**, ShellCheck is clean, and Bash syntax validation passes. The 25 Phase 6 tests cover dry-run purity, config preservation, immutable releases, rollback, non-destructive uninstall, lock/Docker shutdown guards, RTC modes, and disabled-by-default timers.

- Real `systemd-analyze verify` passed for the complete installed unit set. Two isolated releases were installed under `/tmp`, `current` rolled back atomically, executable modes and `VERSION` were verified, and uninstall preserved release history. `systemctl` was stubbed, so no real unit or timer was activated.
- Real `rtcwake` capability/show and `rtcwake -m no -s 300` passed. No shutdown occurred. The destructive `-m off` test remains an explicit separate approval.
- Installer validation was corrected to verify candidate unit command paths before switching `current`; explicit `BACKUP_CONFIG` is now authoritative and cannot silently fall through to host `/etc` configuration.
- Test isolation incident: the Windows-created bundle lost the executable bit on the Docker stub, so an early validation run reached the disposable host's real Docker and restarted containers. All previously running containers recovered; the pre-existing exited migration container remained exited. The helper now copies the stub into each test directory and forces mode `0755`, preventing fallback to the host Docker binary.

**Not performed:** production V2 retirement, production V3 installation, timer activation, real disk/configured-rclone-remote/email validation, destructive RTC off/wake, and the seven-cycle production sign-off.

**The decision that shaped Phase 5 (D-98/D-99):** severity is operator-tunable. Known conditions must stop escalating the subject, or a daily failure email on a server with permanently degraded disks stops being read. But acknowledged codes are suppressed *only* in the subject and severity computation, never in the report body, where they appear under known conditions. Hiding them would conceal a failing disk.

**Hardware note:** the source disk is healthy; the backup *destination* disks are the ones carrying SMART alerts and cannot be replaced yet. Destination write errors are therefore the main hardware risk, which is why per-file rsync error reporting and destination `fsck`/SMART visibility matter.

## Verification Notes (Phase 5)

Verified on the disposable VPS. **285/285 bats tests pass, shellcheck clean on every V3 file**, V2 untouched, host left clean (real `rsync` 3.2.7 intact, 25 containers running, no `backup*` units remaining).

- **Real systemd, not simulated.** `systemd-analyze verify` passes on all five units. `backupctl apply-config` validates the calendar with the real `systemd-analyze calendar` — it accepts `*-*-* 06:30:00` and refuses malformed input, writing no drop-in on refusal. A real `backup.timer` was installed and `list-timers` showed its next elapse.
- **SCH-01 proven by refusal.** `systemctl enable backup.service` failed with "The unit files have no installation config". The service is now structurally impossible to boot-enable, which is exactly what D-43 asked for.
- **Real `msmtp` 1.8.24, unconfigured**, produced `WARNING`/`EMAIL_SPOOLED` and one spool entry. The failure path was driven by the real binary's real failure.

**The two code bugs, both in logic review had passed over.** `severity_suppressed_findings` iterated the four outcome dimensions, but `smart` carries dimension `none` — so `REPORT_ACKNOWLEDGED_CODES` would have looked functional while never suppressing SMART, the one finding it exists for on this server. And `run_set_aggregate` took `(backup, docker, archive, cloud)`, with `docker` wedged between the artifact dimensions; the order caused a silent status swap while writing a test. Reordered to `(backup, archive, cloud, docker)`.

**Incident worth remembering: the test helper overwrote `/usr/bin/rsync` on the VPS.** `localflow_path_without()` symlinked the real binaries into its sandbox `PATH` directory and then `cp`'d stubs over the names it wanted to fake. `cp` follows symlinks, so it wrote *through* the `rsync` symlink and replaced the system binary with a shell stub. Repaired with `apt-get install --reinstall rsync` and verified (ELF, 534680 bytes, 3.2.7). Fixed by writing stubs first with `cat >` and only symlinking names that have no stub. The blast radius was a system binary on a host running 25 unrelated containers, and the mechanism is invisible in review — a test helper must never write into a directory holding symlinks to real binaries.

**Not verified:** a successful send to a real inbox and how the subject renders/truncates in the real mail client (needs production credentials); the report body against a run over the real disks rather than synthesized `result.json` files; and the watchdog firing after a genuinely missed window, which was tested by driving the script with fabricated timestamps. All three belong to Phase 6.

## Verification Notes (Phase 4)

Verified on the disposable VPS. **203/203 bats tests pass, shellcheck clean on every V3 file.**

- Real `tar`, `sha256sum` and **real `rclone` against a `local:` remote**: genuine `copyto`, `lsjson --hash`, `moveto` and `delete` with the actual output formats. Upload, verification, promotion, manifest upload and remote retention all confirmed end to end without OneDrive credentials.
- Real deep verification selected `sha256` and detected a tampered remote object of **identical size** — something a size comparison cannot catch.
- V2 untouched; VPS cleaned afterwards.

**What running the real tool changed.** `rclone lsjson --hash` returns *every* hash the backend can compute (`crc32`, `md5`, `sha1`, `sha256`, `quickxor`, `whirlpool`...). That made the decision not to hardcode the algorithm (D-86) demonstrably necessary rather than just prudent, and it exposed a real flaw: `cloud_deep_verify` took `keys[0]`, which is `crc32`, so it would have verified a multi-gigabyte archive with a 32-bit checksum. Now it picks the strongest hash offered. Review would not have caught this.

Six test-environment defects were fixed, all from the pipeline growing rather than from module logic: two suites drove `bin/backup-run` with the stub rsync (which reports statistics but copies nothing, leaving the archive with nothing to compress) and lacked the cloud stubs, so a routine `bats tests/` run would have tried to reach a real remote; and several aggregate assertions expected `backup_status = SUCCESS` where `WARNING` is correct because no `STORAGES` are configured in tests. No defects were found in the archive, upload or retention logic itself.

**Not verified:** real OneDrive credentials, real QuickXorHash values from Microsoft, and real upload durations. The `local:` remote exercises the same rclone code paths but not the network or the provider's quirks, so `UPLOAD_MAX_SECONDS=14400` remains an unvalidated guess to revisit once a real upload has been timed.

## Verification Notes (Phase 3)

Verified on the disposable Ubuntu VPS. **142/142 bats tests pass, shellcheck clean on every V3 file.**

- Real `rsync` validated end to end against a genuine bind mount, not only the stub: statistics parsed from real output into `metrics`, dated backup directory created, deletions propagated, and a source file named `error.log` copied with zero issues raised — the V2 false positive confirmed fixed against the real tool.
- Phase 2 guarantees did not regress: `real-docker-check.sh` still 9/9.
- V2 untouched (`git diff` empty for `backup-orchestrator.sh`, `lib/common.sh`, `services/`, `report-generator.sh`). VPS cleaned afterwards.

**The defect worth remembering:** `${#STORAGES[@]:-0}` is not valid bash substitution. It does not just print an error — the enclosing `if` evaluates as false, so destination-disk detection never ran. Every disk was classified as non-destination, which silently defeated D-61: a failed backup disk would have been reported as a mere `WARNING` and the snapshot attempted against unmounted storage. Caught only because a test asserted the destination-failure path explicitly.

Four test-side defects were also fixed, all real gaps rather than cosmetic ones: overriding `$PATH` around `run_module` removed `jq` from the runner instead of from the module under test; the helper exported `DATA_DEST`, so the "missing required key" assertion had been passing for the wrong reason; removing the stub directory to use real rsync also removed the `df` stub and tripped the mount guard; and `integration.bats`/`docker-lifecycle.bats` still described the Phase 2 pipeline.

**A real-world confirmation of DOCK-03.** During validation the host acquired `content-collector-migrate-1` in `Exited (0)` state — a one-shot database migration that had finished. V2's `docker start $(docker ps -a -q)` would have re-executed that migration as a side effect of taking a backup. V3 captures only running containers and leaves it alone. The scenario appeared on its own; it was not constructed.

**Not verified:** real UUID mounting, real `fsck` on the degraded destination disks, and real `smartctl` output for those drives — the VPS has no spare disks, so those paths ran against stubs only. Per D-20 they belong to the server run. `MIN_FREE_GB=50` also still needs confirming against storage2's real capacity (D-63).

## Verification Notes (Phase 2)

Verified on the disposable Ubuntu 24.04 VPS against real Docker (19 live containers) and real systemd.

- **75/75 bats tests pass**; `shellcheck` clean on all Phase 1 and Phase 2 files.
- `tests/real-docker-check.sh`: 9/9 against a real daemon, including the DOCK-03 proof that a container stopped before the backup stays stopped.
- **Real `systemctl stop` mid-run: all 19 containers restored by `ExecStopPost`**, capture state cleared, `docker_status: SUCCESS`. Success criterion 5 proven against systemd, not simulated.
- V2 untouched (`git diff` empty for `backup-orchestrator.sh`, `lib/common.sh`, `services/`, `report-generator.sh`).
- Test artifacts, the temporary `/opt/backup-system` install, and the test unit were removed from the VPS afterwards; its containers are all running.

Eight defects were found during validation, all from execution rather than review. The two that mattered most:

1. **Recovery skipped containers that were still shutting down.** A container mid-shutdown reports `Running=true`, so it was classified as healthy, skipped, and then finished stopping — staying down while recovery reported success. This left 4 of 19 containers down on the first real systemd test. Fixed by recomputing the down set on every attempt over the whole captured set (D-45, D-46).
2. **Docker recovery completed successfully but was recorded as `FAILED`.** Inside a signal handler bash's `wait` returns a signal-derived code, so a finalizer that did its job cleanly looked like a failure; the report would have cried wolf on every `systemctl stop`. Fixed with the `$MODULE_STATUS_FILE` contract (D-47).

Also fixed: `bats tests/` was stopping every container on the host once the real module was wired in (D-52), interrupted modules were left stuck at `RUNNING` (D-49), finalizers were interruptible by a repeated signal (D-48), aggregates were left null on interrupted runs (D-50), and the runner did not pass run context to module subprocesses (D-51).

**Not verified:** behaviour against the real backup server's disks, storage mounts, and production credentials. The validation host is a generic VPS; per D-20 those checks belong to later phases.

## Verification Notes (Phase 1)

Fully verified on a disposable Ubuntu 24.04 host (bash 5.2.21, jq 1.7, flock from util-linux, Bats 1.10.0, ShellCheck 0.9.0). Confirmed first that the host was **not** the production backup server (no `/opt/backup-system`, `/storage*`, `/srv/DATA`, or backup units), so the V2 install was never at risk.

**Final result: 31/31 bats tests pass; shellcheck clean on all Phase 1 files.**

Eight real bugs were found and fixed during verification. Four surfaced from manual execution on Windows/Git Bash, and four more only surfaced on Linux under bats (which runs test bodies with `set -e`):

1. `state_init_run` was called via `$(...)` everywhere, losing the globals it sets to a subshell — changed the calling convention and documented it in the function header.
2. `module_set_result` used jq's `fromdateiso8601`, which only accepts UTC `Z` timestamps and rejects the offset-aware form D-18 requires — duration is now computed with `date -d`.
3. The `MODULES_DIR` default in `runner.sh` was applied eagerly at source time, silently overriding the caller's own default — made lazy inside `register_module`.
4. A module killed by the finalizer trap stayed stuck at `RUNNING` forever — now recorded as `FAILED`/`MODULE_SIGNALED` (closes a D-13 gap).
5. **`wait "$pid"` in `run_single_module` aborted the runner under `set -e`** whenever a module failed. Capturing failure without dying is the entire purpose of that function (D-01), so it must not depend on errexit; now `wait ... || exit_code=$?`.
6. **The finalizer trap handler aborted mid-way under `set -e`**, because `kill`/`wait` on the killed module returned non-zero — meaning finalizers, and therefore Docker recovery, would silently never run. Every step in the handler is now explicitly errexit-safe. This was the most serious defect found.
7. `[ -s "$file" ] && var=$(<"$file")` as a standalone statement returns non-zero when the file is empty, also tripping `set -e` — rewritten as if-blocks.
8. `validate_reason_code`'s intentional non-zero return (the D-10 fallback signal) was never consumed, so it both tripped `set -e` and meant the WARN event D-10 requires was never emitted. Now handled explicitly and the WARN is actually logged.

Behaviour confirmed by direct observation on Linux:

- Fixture pipeline produces exactly the `result.json` in `01-PLAN.md` §4.9 (preflight/storage SUCCESS, rsync FAILED, archive SKIPPED/DEPENDENCY_FAILED, both finalizers SUCCESS, `backup_status=FAILED`, `docker_status=SUCCESS`).
- `orchestrator.log` holds only lifecycle events; module logs interleave raw tool output with structured lines, one file per module (D-14..D-16).
- Lock rejection is deterministic: with the lock held, a second run exits 2 and **creates no state directory at all**, proving the lock is taken before state init.
- Under 8 simultaneous invocations, exactly one run acquired the lock and the other seven exited 2, with a single complete and valid `result.json` produced.
- `SIGKILL`ing the lock holder frees the lock immediately and the next run proceeds — the V2 stale-PID-file failure mode is genuinely gone.
- Zero stale `result.json.tmp.*` files left behind.

Test artifacts and the temporary install were removed from the host afterwards; its 18 running containers were never touched (Phase 1 contains no Docker code).

**Caveat:** validation ran on a generic Ubuntu box, not on hardware resembling the target server. Behaviour involving the real disks, systemd units, Docker workloads, and production credentials still needs confirmation on the actual server per D-20, and remains scoped to later phases.

## Planning Artifacts

- Project context: `.planning/PROJECT.md`
- Requirements: `.planning/REQUIREMENTS.md`
- Roadmap: `.planning/ROADMAP.md`
- Codebase map: `.planning/codebase/`
- V3 gap map: `.planning/codebase/V3_GAP_MAP.md`
- Source plan: `PLANO_BACKUP_V3.md`
- Phase 1 plan: `.planning/phases/01-foundation-runner-and-state/01-PLAN.md`
- Phase 2 context: `.planning/phases/02-docker-safety/02-CONTEXT.md`
- Phase 2 plan: `.planning/phases/02-docker-safety/02-PLAN.md` (outcome in §9)
- Phase 3 context: `.planning/phases/03-local-backup-flow/03-CONTEXT.md`
- Phase 3 plan: `.planning/phases/03-local-backup-flow/03-PLAN.md` (outcome in §9)
- Phase 4 context: `.planning/phases/04-archive-onedrive/04-CONTEXT.md`
- Phase 4 plan: `.planning/phases/04-archive-onedrive/04-PLAN.md` (outcome in §9)
- Phase 5 context: `.planning/phases/05-reporting-scheduling/05-CONTEXT.md`
- Phase 5 plan: `.planning/phases/05-reporting-scheduling/05-PLAN.md` (outcome in §9)
- Phase 6 production cutover plan: `.planning/phases/06-power-cycle-and-production-rollout/06-03-PLAN.md`

## Phase Status

| Phase | Name | Status |
|-------|------|--------|
| 1 | Foundation Runner and State | Complete (verified on Linux: 31/31 bats, shellcheck clean) |
| 2 | Docker Safety | Complete (75/75 bats, real Docker + real systemd verified) |
| 3 | Local Backup Flow | Complete (142/142 bats, real rsync verified) |
| 4 | Archive and OneDrive Verification | Complete (203/203 bats, real rclone verified) |
| 5 | Integrated Reporting and Scheduling | Complete (285/285 bats, real systemd + real msmtp verified) |
| 6 | Power Cycle and Production Rollout | Implementation complete; production cutover planned in 06-03, not executed |

## Decisions

- Use guided workflow mode.
- Use standard phase granularity.
- Track `.planning/` in Git.
- Use research, plan check, verifier, and drift guard.
- Use balanced model profile.
- Use horizontal roadmap layers.
- Use lean PR body sections.

## Next Command

Review and fill `.planning/phases/06-power-cycle-and-production-rollout/06-03-PLAN.md`; production execution starts only after explicit GO.
