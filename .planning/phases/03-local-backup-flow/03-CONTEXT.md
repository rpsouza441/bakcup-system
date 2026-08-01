# Phase 3: Local Backup Flow - Context

**Gathered:** 2026-07-26
**Status:** Ready for planning

<domain>
## Phase Boundary

Port the local backup path into the V3 runner: preflight validation, physical storage mounting, SMART collection, preventive cleanup, and the rsync snapshot. The snapshot placeholder in `bin/backup-run` is replaced by the real rsync module, and Docker is restored immediately after rsync rather than at the end of the run.

In scope: `modules/preflight.sh`, `modules/storage.sh`, `modules/smart.sh`, `modules/cleanup-pre.sh`, `modules/rsync.sh`, a V3 config loader, and the tests for them.

Out of scope: archive/TAR and OneDrive (Phase 4), reporting and scheduling (Phase 5), installer, rollback and power cycle (Phase 6). Retention of TARs and remote artifacts stays in Phase 4; only the preventive, space-driven cleanup that must happen *before* the snapshot belongs here. The report finalizer remains a placeholder.

</domain>

<decisions>
## Implementation Decisions

### Rsync Result Classification
- **D-53:** Outcome is determined by rsync's real exit code together with rsync's own diagnostic lines. The V2 approach of searching the transfer log for the words "error" or "failed" is removed: it produced false positives from ordinary filenames such as `error.log`.
- **D-54:** Exit code mapping: `0` → `SUCCESS`; `24` (source files vanished during transfer) → `WARNING`, since this is normal on a live system; `23` (partial transfer) → `WARNING` with the snapshot still treated as valid; any other non-zero → `FAILED`.
- **D-55:** For degraded outcomes the module extracts the specific failing paths from rsync's own messages and records one `issues[]` entry per affected file, up to a bounded count. The requirement is that the error log identifies what actually failed rather than reporting that errors were merely possible.
- **D-56:** `--progress` is removed, since it bloated the aggregate log in a non-interactive service. `--stats` is used instead and the statistics are read from the structured stats block rather than by counting log lines with grep.
- **D-57:** The rsync module never deletes anything itself. All deletion belongs to `cleanup-pre` or to Phase 4 retention.
- **D-75:** `--ignore-errors` is removed from the rsync options. The flag exists only to disable rsync's own interlock, which by default declines to carry out deletions when I/O errors occurred. Keeping it buys nothing while the source is healthy, and removing it costs only that deletions are postponed to the next clean run. Note the factual correction that produced this reasoning: the concern was originally framed around degraded *source* disks, but the source is healthy and it is the backup *destination* disks that carry alerts.
- **D-76:** Because the destination is the degraded side, write errors on the backup disk are the higher-order hardware risk, not source read errors. This raises the practical importance of naming affected files from rsync's own diagnostics and of surfacing `fsck` code 4 and SMART alerts for the destination disks in the daily report.

### Storage Mounting and fsck
- **D-58:** `fsck.ext4 -y` before mounting is retained deliberately. The operational rationale is that it prevents many basic disk problems and that replacing the ageing disks is not currently affordable, so they will be used until they fail. This overrides the recommendation to remove automatic repair.
- **D-59:** fsck's exit code is captured and classified structurally instead of being discarded: `0` clean, `1` errors corrected, `2` corrected and reboot advised, `4` uncorrected errors remain, `>=8` operational failure. Code `4` is surfaced as an explicit warning because it is the signal that a disk is failing, and it must reach the report rather than being buried in a log.
- **D-60:** fsck's outcome alone never aborts the backup. Whether the filesystem mounts is what decides the storage result.
- **D-61:** The `storage` module returns `FAILED` only when the disk holding the rsync destination is unavailable. Any other storage failing produces `WARNING` with a per-disk `issues[]` entry. This replaces V2's `exit 1` on a critical-flagged disk and lets the runner's existing dependency rules skip the snapshot and downstream artifacts while Docker recovery and the report still run.

### Free Space and Preventive Cleanup
- **D-62:** An absolute free-space threshold (`MIN_FREE_GB`, read with `df`) replaces V2's rule of requiring 1.5x the `du` of the source. `du` on the source is removed from the backup path entirely: it walks the whole tree without a timeout and was the shape of call that previously hung the report generator. A proportional rule is also the wrong model for an incremental destination, where only deltas and the backup directory grow.
- **D-63:** The default threshold is a placeholder to be confirmed against the real capacity of storage2 on the server.
- **D-64:** Space-driven deletion moves out of the rsync module into `cleanup-pre`, which must never remove the last valid backup. V2 ran `find ... -mtime +3 -exec rm -rf {}` inside the rsync step with no such guarantee.

### Snapshot Layout
- **D-65:** Daily incremental folders move from day-of-month (`07`, `21`) to `YYYY-MM-DD`, for legibility during a restore.
- **D-66:** Cross-phase consequence: Phase 4 retention must match the new pattern and must also still recognise the legacy day-number folders that already exist on the server, so the transition does not orphan them.

### SMART
- **D-67:** SMART runs before `docker-stop`, so its runtime never counts towards container downtime.
- **D-68:** SMART never returns `FAILED` and nothing depends on it. It must not be capable of preventing the service from running.
- **D-69:** SMART emits structured per-device results into `issues[]` rather than only writing a text report for later parsing.

### Configuration
- **D-70:** V3 gets its own config loader with no compatibility shim for V2. The user's position is that V3 will not be deployed until it is ready, so there is no need to accommodate the existing system. Resolution order: `$BACKUP_CONFIG`, then `/etc/backup-system/backup.conf`, then the repository's `config/backup.conf`.
- **D-71:** The loader never calls `exit` when configuration is missing, unlike `lib/common.sh`. Missing or invalid configuration is reported by `preflight` as a structured failure, because the runner forbids a module from terminating the run.

### Preflight
- **D-72:** Preflight validates required commands, configuration presence, required paths, and plausible system time.
- **D-73:** Clock validation waits for NTP synchronisation for a bounded, configurable period (120 seconds by default) and checks that the date falls in a plausible range. If the clock is still invalid, preflight fails so that no artifacts are created with absurd dates, while Docker recovery and the report still run.

### Pipeline Order
- **D-74:** The pipeline becomes:

```
preflight -> storage -> smart -> cleanup-pre -> docker-stop -> rsync
                                               docker-start (finalizer)
                                               report       (finalizer, placeholder until Phase 5)
```

  `smart` has no dependents. Docker is stopped as late as possible and restored immediately after rsync, keeping the downtime window around the snapshot only.

### Agent's Discretion
- Exact parsing of rsync's diagnostic lines and the cap on per-file issues recorded.
- Stub design for `smartctl`, `mount`, `blkid`, `fsck`, and `df` in tests.
- The `MIN_FREE_GB` default, pending real capacity figures.
- Internal layout of the config loader.

</decisions>

<canonical_refs>
## Canonical References

**Downstream agents MUST read these before planning or implementing.**

### Product and Architecture
- `PLANO_BACKUP_V3.md` - §4 proposed flow, §4.1 minimising downtime, §6.2 clock protection, §8.3 retention policy, §11 logging rules (no `--progress`, real exit codes, ISO 8601, no credentials), §13 configuration and secrets layout, §15 test matrix rows for missing storage and rsync failure.
- `.planning/REQUIREMENTS.md` - LOCAL-01 through LOCAL-05.
- `.planning/ROADMAP.md` - Phase 3 goal, success criteria, expected files.
- `.planning/phases/03-local-backup-flow/03-DISCUSSION-LOG.md` - alternatives considered (audit only, not planning input).

### Completed Foundation (Phases 1 and 2, verified on a real host)
- `lib/runner.sh` - module registration, dependencies, finalizers, and the module contract: exit `0`/`2`/other maps to SUCCESS/WARNING/FAILED, plus `$MODULE_REASON_FILE`, `$MODULE_SUMMARY_FILE`, `$MODULE_ISSUES_FILE`, `$MODULE_STATUS_FILE`.
- `lib/state.sh` - `result.json` schema and atomic writes; `issues[]` is the carrier for per-item findings.
- `lib/logging.sh` - orchestrator log holds lifecycle events only; full command output goes to the per-module log.
- `lib/reason-codes.sh` - central catalog; Phase 3 adds the `PREFLIGHT_*`, `STORAGE_*`, `SMART_*`, `CLEANUP_*`, and `RSYNC_*` codes.
- `lib/docker.sh`, `modules/docker-stop.sh`, `modules/docker-start.sh`, `bin/docker-recover` - the snapshot sits between stop and the restore finalizer.
- `.planning/phases/02-docker-safety/02-PLAN.md` §9 - defects found by execution rather than review; the same validation discipline applies here.

### Brownfield Code Being Ported
- `services/rsync-backup.sh` - the grep false positive, `--progress`, the emergency `rm -rf`, and the day-of-month backup dir.
- `services/storage-mounts.sh` and `lib/common.sh::mount_by_uuid` - UUID retry, fsck, mount, and the `exit 1` on critical failure.
- `services/smart-check.sh` - device scan and per-device attribute extraction worth reusing.
- `services/cleanup.sh` - retention patterns; only the pre-snapshot part belongs to this phase.
- `.planning/codebase/V3_GAP_MAP.md` - the rsync and storage migration steps.

</canonical_refs>

<code_context>
## Existing Code Insights

### Specific V2 Defects This Phase Must Fix
- `services/rsync-backup.sh`: `grep -qi "error\|failed"` on the transfer log reports failure for ordinary filenames; `--progress` in a non-interactive service; `exit 1` on failure aborting the whole chain; statistics derived from `grep -c " >f"` and similar, which is fragile; `du -sh` called twice at the end with no timeout.
- `lib/common.sh::check_disk_space`: `du -sk` over the entire source with no timeout, requiring 1.5x that size free.
- `lib/common.sh`: sources the config at load time and calls `exit 1` if absent; defines a PID-file lock that V3 already replaced with `flock`.
- `services/storage-mounts.sh`: `exit 1` on a critical storage failure, aborting everything including Docker restore.
- `services/smart-check.sh`: writes a text report intended to be parsed later; V3 needs structured results. Note it already handles `nvme` versus SATA/SAS attribute extraction, which is worth preserving.
- `services/cleanup.sh`: finds daily folders with the regex `[0-9]{1,2}`, which the move to `YYYY-MM-DD` invalidates.

### Reusable Assets
- SMART device scanning (`smartctl --scan`) and the per-type attribute extraction logic.
- UUID presence retry (`check_uuid_exists`) and mount-by-UUID mechanics.
- The retention day values already in `config/backup.conf.example`.

### Integration Points
- Modules receive the run context from the runner via exported `BACKUP_RUN_ID`, `BACKUP_RUN_DIR`, and the path overrides, which the tests rely on to stay away from real system paths.
- `modules/rsync.sh` occupies the slot currently held by the fixture `snapshot-placeholder` in `bin/backup-run`.
- Phase 4's archive module will depend on `rsync` reaching `SUCCESS` or `WARNING`.

</code_context>

<specifics>
## Specific Ideas

- The rsync log must make it possible to say which files failed, not merely that something might have. That is the whole point of dropping the text search in favour of rsync's own messages plus the exit code.
- Keep the stop window tight: SMART, mounting, and preventive cleanup all happen before containers are stopped.
- The disks are known to be degraded and cannot be replaced yet, so fsck findings and SMART alerts need to be visible in the daily report rather than buried in logs.

</specifics>

<deferred>
## Deferred Ideas

- Replacing `fsck -y` with a review-first workflow once disk replacement becomes possible.
- Database-aware quiescing or native dumps before the snapshot (`STACK-01`).
- Per-stack source mappings.

</deferred>

---

*Phase: 3-Local Backup Flow*
*Context gathered: 2026-07-26*
