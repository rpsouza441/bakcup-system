# Phase 4: Archive and OneDrive Verification - Context

**Gathered:** 2026-07-26
**Status:** Ready for planning

<domain>
## Phase Boundary

Make the local archive and the remote copy independently verifiable. In scope: creating the TAR after Docker has been restored, validating it locally and recording size and SHA-256, uploading with `rclone copyto` to a `.partial` remote path, verifying the remote object before promoting it to its final name, uploading a manifest, and retention that never removes the last valid remote backup and cleans orphaned partials separately.

Out of scope: report content, email delivery and spooling, timers (Phase 5); installer, rollback, `rtcwake` (Phase 6); Restic to S3 (`REST-01`). The report finalizer stays a placeholder.

</domain>

<decisions>
## Implementation Decisions

### Archive Creation
- **D-77:** The archive module is independent of cloud availability. V2 refused to create the TAR at all unless the OneDrive mount was mounted and healthy, which made a cloud problem cost the local artifact too.
- **D-78:** `tar.gz` is retained, with the format configurable. The single-file archive exists for straightforward manual recovery including on Windows, so compatibility outweighs zstd's speed for this version.
- **D-79:** Archive name becomes `backup_<host>_YYYY-MM-DDTHH-MM-SS.tar.gz`. The `backup_` prefix is kept deliberately so existing retention patterns continue to match both old and new files.
- **D-80:** The archive is written to a configurable `ARCHIVE_DIR`, defaulting to `$DATA_DEST` to preserve current behaviour. The variable exists so the compressed copy can later be moved off the degraded destination disk without a code change; note it competes with the snapshot for the free space `MIN_FREE_GB` guards.
- **D-81:** Local validation records an integrity listing result, the byte size, and the SHA-256 (ARC-02). Sizes come from `stat` on the local file, never from `du -h` or from reading through the rclone mount.

### Docker Restore Before Archive
- **D-82:** Docker restore is registered twice: as an ordinary module immediately after rsync, and as the existing mandatory finalizer. The ordinary registration is what satisfies ARC-01, since the archive must run with containers already up; the finalizer remains the guarantee for failure, signal, and timeout paths. This is safe only because `bin/docker-recover` is idempotent and treats absent capture state as a successful no-op, which Phase 2 established and tested. Without this, archive and upload would have run with containers still stopped, defeating the short downtime window the project exists to achieve.

### Upload
- **D-83:** Upload uses `rclone copyto` directly to the remote, never `cp` into the VFS mount. The mount remains for interactive use, but the backup no longer depends on it. V2's approach was unsound in three separate ways: `--vfs-cache-mode writes` meant `cp` returned before data reached OneDrive; the subsequent size comparison read the VFS cache rather than the remote; and each retry restarted the copy against the *final* filename, so a failing attempt could truncate a good previous archive.
- **D-84:** No short fixed timeout. A high ceiling is combined with rclone's own stall detection (`--contimeout`, `--timeout`, `--retries`) so a slow transfer continues while a frozen one is aborted. V2's `timeout 300` is the likely cause of the currently reported tar.gz timeout. The ceiling must remain below the unit's `TimeoutStartSec` or systemd kills the run first.
- **D-85:** Upload targets a `.partial` remote path (OD-01).

### Remote Verification and Promotion
- **D-86:** Verification compares the remote size against the local size and records the remote hash reported by the backend. rclone already verifies the checksum at the end of each transfer and fails the transfer on mismatch, so this confirms the object independently without re-reading the local file.
- **D-87:** A full `rclone check`, which re-reads the local archive to recompute its hash, is not the default: it would mean another multi-gigabyte read on the degraded destination disk to confirm something already confirmed. It stays available as a configuration option.
- **D-88:** The remote object is promoted from `.partial` to its final name only after verification passes (OD-02). A file bearing the final name is therefore validated by construction, which is what lets retention treat final-named files as valid.
- **D-89:** The manifest is uploaded after the TAR has been promoted, so a manifest only ever exists for an archive that passed verification, and a recovery can verify the file without this system or server access.

### Retention
- **D-90:** Retention treats final-named remote files as valid and never removes the newest one, whatever its age (OD-03).
- **D-91:** Orphaned `.partial` files are removed once older than 24 hours (OD-04). The age threshold exists so a transfer in progress is never deleted, even though `flock` already prevents concurrent runs.
- **D-92:** `TAR_RETENTION_DAYS` splits into separate local and remote values: local stays at 4, matching current practice on the space-constrained disk, and remote moves to 7, the stated ideal, since OneDrive is not space-constrained. This resolves the discrepancy between `PLANO_BACKUP_V3.md` §8.3 (4 days) and `config/backup.conf.example` (7 days).
- **D-93:** Local incremental-folder retention must match Phase 3's `YYYY-MM-DD` naming *and* still recognise the legacy day-of-month folders already on the server, or those become orphaned (carried from D-66).

### Status Reporting
- **D-94:** Archive and cloud states are independent module results: local archive success must never be presented as cloud success. This targets the 11 July report that showed `TAR: OK` purely because the local TAR existed while the upload had failed.
- **D-95:** `result.json` gains a third aggregate dimension alongside backup and docker, for cloud status. D-06 established a two-dimension email subject before the cloud existed as a separate concern; Phase 4 produces the data and Phase 5, which owns reporting, decides the subject format.
- **D-96:** A snapshot that produced only `WARNING` is still archived and uploaded, flagged in the report. The operational rationale is that the email warning is what prompts investigation, and with three to five retained versions one warned version is not a serious problem. Refusing to archive would instead mean no offsite copy at all that day.

### Agent's Discretion
- Exact rclone flag set for stall detection and retries.
- Manifest file format and field naming.
- Layout of the cloud helper library and the rclone stub for tests.
- Whether SHA-256 is computed during or after archive creation.

</decisions>

<canonical_refs>
## Canonical References

**Downstream agents MUST read these before planning or implementing.**

### Product and Architecture
- `PLANO_BACKUP_V3.md` - §8 OneDrive strategy in full (§8.1 why not `cp` on the mount, §8.2 archive format and manifest fields, §8.3 retention rules), §4 flow ordering, §10 the specific reporting defects observed on 11 July, §11 logging rules including redacting tokens and never logging credentials, §15 test matrix rows for OneDrive unavailable, upload exceeding hours, and partial remote files.
- `.planning/REQUIREMENTS.md` - ARC-01, ARC-02, OD-01 through OD-04, TEST-03.
- `.planning/ROADMAP.md` - Phase 4 goal, success criteria, expected files.
- `.planning/phases/04-archive-onedrive/04-DISCUSSION-LOG.md` - alternatives considered (audit only, not planning input).

### Completed Foundation (Phases 1-3, verified on a real host)
- `lib/runner.sh` - module contract: exit `0`/`2`/other maps to SUCCESS/WARNING/FAILED, plus `$MODULE_REASON_FILE`, `$MODULE_SUMMARY_FILE`, `$MODULE_ISSUES_FILE`, `$MODULE_STATUS_FILE`, `$MODULE_METRICS_FILE`.
- `lib/state.sh` - `result.json` schema, `module_set_metrics`, `run_set_aggregate` (which this phase extends with a third dimension).
- `lib/disk.sh` - bounded disk helpers; the precedent that no call in the backup path may walk a tree or run without a timeout.
- `bin/docker-recover` - idempotent, which is what makes D-82's double registration safe.
- `modules/rsync.sh` - produces the snapshot at `$DATA_DEST/Atual` that the archive compresses; its `WARNING` outcomes still satisfy the dependency.
- `.planning/phases/03-local-backup-flow/03-PLAN.md` §9 - the validation discipline and the kind of defect that only execution reveals.

### Brownfield Code Being Replaced
- `services/tar-backup.sh` - the `timeout 300 cp` into the VFS mount, the retry loop that truncates the final filename, the size comparison against the cache, and the refusal to create a TAR when the mount is unhealthy.
- `services/cleanup.sh` - remote retention performed with `rm` through the mount, and the daily-folder regex that Phase 3's rename invalidated.
- `systemd/rclone-onedrive@.service` - the mount definition: remote is `onedrive:`, instance name is the folder, `--vfs-cache-mode writes`.
- `.planning/codebase/V3_GAP_MAP.md` - archive and OneDrive migration steps.

</canonical_refs>

<code_context>
## Existing Code Insights

### Specific V2 Defects This Phase Must Fix
- `services/tar-backup.sh`: aborts before creating the TAR if the OneDrive mount is not healthy, so a cloud outage also costs the local archive; `timeout 300 cp` cannot finish a multi-gigabyte transfer; the retry loop copies to the final filename, so attempt two truncates whatever attempt one produced; `stat` on the mount path reads the VFS cache, making the size check meaningless; no SHA-256; `du -h` used for size reporting.
- `services/cleanup.sh`: deletes remote files through the mount with a 60s timeout, has no concept of a validated artifact, and can in principle remove the last remaining remote backup.
- Reported symptom to resolve: the tar.gz step currently times out, and because Docker restore sat after it in the V2 chain, that timeout also prevented containers from restarting. Phase 2 fixed the second half; this phase fixes the first.

### Reusable Assets
- The retention day values and `TAR_COPY_RETRIES` intent from `config/backup.conf.example`.
- `tar -tzf` integrity listing, which is a sound check worth keeping.
- The existing rclone remote configuration and mount units, which stay untouched.

### Integration Points
- `modules/archive.sh` depends on `rsync`; `modules/onedrive.sh` depends on `archive`; `modules/retention.sh` depends on `onedrive` for remote cleanup but must still prune locally when the cloud is unavailable.
- Docker restore is registered as an ordinary module between `rsync` and `archive` (D-82).
- Phase 5's report reads the archive and cloud metrics and the third aggregate dimension from `result.json`.

</code_context>

<specifics>
## Specific Ideas

- Never treat an asynchronous mount write as backup success. The remote object is only real once `rclone` reports the transfer complete and the object verifies.
- A file bearing the final remote name is by construction verified, because promotion happens only after verification. Retention depends on that invariant.
- Credentials and tokens must never reach logs or the report; rclone output may contain authenticated URLs (`PLANO_BACKUP_V3.md` §11).

</specifics>

<deferred>
## Deferred Ideas

- `tar.zst` or split volumes if upload size becomes a constraint.
- Full `rclone check` as a periodic separate verification rather than per-run.
- Restic to AWS S3 as an independent project (`REST-01`, `REST-02`).
- Per-stack archives (`STACK-01`).

</deferred>

---

*Phase: 4-Archive and OneDrive Verification*
*Context gathered: 2026-07-26*
