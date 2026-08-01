# Phase 4: Archive and OneDrive Verification - Discussion Log

> **Audit trail only.** Do not use as input to planning, research, or execution agents.
> Decisions are captured in CONTEXT.md; this log preserves the alternatives considered.

**Date:** 2026-07-26
**Phase:** 4-Archive and OneDrive Verification
**Areas discussed:** Upload mechanism and timeout, remote verification depth, archive location, compression, naming, archiving a warned snapshot, `.partial` cleanup, retention days, manifest, status reporting

---

## Upload Mechanism and Timeout

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Upload path | `rclone copyto` direct to remote; `cp` into the VFS mount (V2) | `rclone copyto` |
| Upload time limit | No limit; high ceiling plus rclone stall detection; short fixed timeout (V2: 300s) | High ceiling plus stall detection |

**User's choice:** Upload through rclone is very slow, and since it is separate from the backup itself there is no reason for a tight limit, but something is needed so it cannot run indefinitely. Something very high.

**Notes:** V2's `timeout 300 cp` into the VFS mount is the likely cause of the reported tar.gz timeout: five minutes cannot complete a multi-gigabyte transfer. Worse, `--vfs-cache-mode writes` means `cp` returns once data is in the local cache, so the size comparison that followed read the cache rather than the remote, and each of the three retries restarted the copy against the *final* filename, truncating a possibly good previous file. The ceiling must stay below the unit's `TimeoutStartSec` or systemd terminates the run first.

---

## Remote Verification Depth

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| What counts as verified | Remote size only; remote size plus the hash the backend already computed; full `rclone check` re-reading the local file | Size plus recorded remote hash |

**User's choice:** Asked for clarification, then accepted the recommendation.

**Notes:** rclone already verifies the checksum at the end of each transfer for backends that support one, and fails the transfer on mismatch. The rejected third option would re-read a multi-gigabyte file on the degraded destination disk to confirm something already confirmed. Kept available as a configuration option rather than the default.

---

## Archive Location

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Where the TAR is written | Configurable, defaulting to `$DATA_DEST`; fixed at `$DATA_DEST` (V2); separate disk | Configurable, default unchanged |

**User's choice:** Agreed.

**Notes:** Keeping the default preserves current behaviour, while the variable allows moving the compressed copy off the degraded destination disk later without a code change. The TAR competes with the snapshot for the same free space that `MIN_FREE_GB` guards.

---

## Compression Format

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Format | `tar.gz`; `tar.zst`; split volumes | `tar.gz` |

**User's choice:** Keep tar.gz.

**Notes:** The single-file archive exists for straightforward manual recovery, including on Windows, so maximum compatibility outweighs zstd's speed for this version. Left configurable.

---

## Archive Filename

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Name | `backup_<host>_YYYY-MM-DDTHH-MM-SS.tar.gz`; V2's `backup_YYYYMMDD_HHMMSS.tar.gz` | Host and readable date added |

**User's choice:** Use the recommendation.

**Notes:** The `backup_` prefix is retained deliberately so existing retention patterns keep matching both old and new files.

---

## Archiving a Snapshot That Produced Warnings

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Snapshot with rsync WARNING | Archive and upload it, flagged; refuse to archive | Archive it, flagged |

**User's choice:** Yes, archive it. The email warning is what prompts investigation so the next run is clean, and with three to five versions retained a single warned version is not a serious problem.

**Notes:** This confirms the runner's existing dependency behaviour, where WARNING satisfies a prerequisite, is what is wanted here rather than something to special-case.

---

## Orphaned `.partial` Files

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| When to delete | Older than 24h; immediately; never | Older than 24h |

**User's choice:** Asked for clarification; the recommendation stands.

**Notes:** A run that dies mid-upload leaves a remote temporary file consuming quota indefinitely. The age threshold exists so a transfer in progress is never deleted, even though `flock` already prevents concurrent runs.

---

## Retention Days

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| TAR retention | Single value for both; separate local and remote values | Separate values |
| Values | 4 (current practice); 7 (stated ideal) | local 4, remote 7 |

**User's choice:** Seven is the ideal, but only four have been used in practice.

**Notes:** Splitting the setting resolves the tension directly rather than compromising: local space is the scarce resource and stays at the practised 4, while OneDrive is not space-constrained and moves to the stated ideal of 7. This also settles the discrepancy between `PLANO_BACKUP_V3.md` §8.3 (4 days) and `config/backup.conf.example` (7 days).

---

## Manifest

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Manifest upload | Uploaded after the TAR is promoted; not uploaded; uploaded first | After promotion |

**User's choice:** Agreed.

**Notes:** Uploading after promotion means a manifest only ever exists for an archive that passed verification, and lets a recovery verify the file without this system or access to the server.

---

## Status Reporting

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Cloud failure with a valid local archive | Three independent statuses plus a new `cloud_status` aggregate dimension; fold cloud into the backup status | Independent statuses plus a third dimension |

**User's choice:** Yes and no - the statuses should be separate: the backup was success, the TAR was success, the upload was failed. Could not recall what was decided about the email subject.

**Notes:** The email decision was D-06 in Phase 1, which established a two-dimension subject such as `[BACKUP:SUCCESS][DOCKER:SUCCESS]`. That predates the cloud existing as a separate concern, and the user's own phrasing exposes the gap. Resolved by having Phase 4 produce a third aggregate dimension in `result.json` and leaving the subject format to Phase 5, which owns reporting. This also directly addresses the 11 July report that showed `TAR: OK` purely because the local TAR existed while the upload had failed.

---

## Docker Restore Before Archive (raised during planning)

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Satisfying ARC-01 | Register Docker restore as a normal module after rsync while keeping the finalizer as backstop; move archive into the finalizer stage; drop the requirement | Normal module plus finalizer backstop |

**Notes:** Not raised by the user; found while reconciling the phases. ARC-01 requires the archive to run only after Docker has been restored, but Phase 2 registered Docker restore solely as a finalizer, and finalizers run after all ordinary modules. Archive and upload would therefore have run with containers still stopped, defeating the whole point of the short downtime window. Resolved by registering restore twice under different names: an ordinary module right after rsync, and the existing finalizer as the guarantee. This is only safe because `bin/docker-recover` is idempotent and treats absent capture state as a successful no-op, which Phase 2 established and tested.

---

## Agent's Discretion

- Exact rclone flag set for stall detection and retries.
- Manifest file format and field naming.
- Layout of the `lib/cloud.sh` helpers and the rclone stub for tests.
- Whether SHA-256 is computed during or after archive creation.

## Deferred Ideas

- `tar.zst` or split volumes if upload size becomes a constraint.
- Full `rclone check` as a periodic separate verification rather than per-run.
- Restic to S3 as an independent project (`REST-01`).
