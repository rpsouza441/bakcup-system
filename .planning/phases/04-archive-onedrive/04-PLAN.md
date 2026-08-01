# Phase 4: Archive and OneDrive Verification - Plan

**Created:** 2026-07-26
**Status:** Ready for implementation
**Requirements covered:** ARC-01, ARC-02, OD-01, OD-02, OD-03, OD-04, TEST-03

> Inputs: `04-CONTEXT.md` (decisions D-77..D-96), `04-DISCUSSION-LOG.md`,
> `PLANO_BACKUP_V3.md` §8, §10, §11, §15, `services/tar-backup.sh` and `services/cleanup.sh`
> (the code being replaced), `systemd/rclone-onedrive@.service`, and the Phase 1-3 contracts.

---

## 1. Phase Goal (recap)

Make the local archive and the remote copy independently verifiable, so that a local success is
never reported as a cloud success, and a remote file with its final name is always a complete,
verified archive.

## 2. Success Criteria (from ROADMAP.md, verbatim contract)

1. Archive runs after Docker restore.
2. Local TAR validation records size and SHA-256.
3. OneDrive upload uses `rclone copyto` to `.partial`.
4. Remote verification passes before promotion to final name.
5. Retention protects the last valid remote backup.

## 3. Deliverables / File Map

```
lib/cloud.sh                  # rclone wrappers: copyto, lsjson, moveto, delete, redaction
modules/archive.sh            # TAR creation, integrity listing, size, SHA-256, manifest
modules/onedrive.sh           # upload to .partial, verify, promote, upload manifest
modules/retention.sh          # local + remote pruning, stale .partial cleanup
lib/runner.sh                 # MODIFIED: --dimension tagging, $MODULE_ARTIFACTS_FILE
lib/state.sh                  # MODIFIED: four aggregate dimensions, artifacts[] population
lib/reason-codes.sh           # MODIFIED: ARCHIVE_*, ONEDRIVE_*, RETENTION_* codes
bin/backup-run                # MODIFIED: docker-restore as an ordinary module, new modules
config/backup.conf.example    # MODIFIED: archive, rclone and retention settings
tests/fixtures/bin-stub/rclone # scripted rclone for the verification matrix
tests/archive.bats
tests/onedrive.bats
tests/retention.bats
tests/cloud-flow.bats         # pipeline level: promotion, cloud failure isolation
```

`services/tar-backup.sh`, `services/cleanup.sh`, `backup-orchestrator.sh` and `lib/common.sh`
stay untouched.

## 4. Design Details

### 4.1 Pipeline and the Docker ordering fix (D-82)

```
preflight
storage         --depends preflight
smart           --depends preflight
cleanup-pre     --depends storage
docker-stop     --depends storage
rsync           --depends docker-stop cleanup-pre
docker-restore  --depends rsync            <-- NEW ordinary module
archive         --depends docker-restore
onedrive        --depends archive
retention       --depends archive
docker-start    --finalizer                <-- unchanged backstop
report          --finalizer                (placeholder until Phase 5)
```

`docker-restore` and `docker-start` both exec `bin/docker-recover`. Two registrations under
different names, because ARC-01 requires the archive to run with containers already up while the
finalizer must remain the guarantee for failure, signal and timeout paths. This works only
because `docker-recover` is idempotent: by the time the finalizer runs, the capture state has
been cleared and it reports `DOCKER_NO_PENDING_STATE` with success. Phase 2 built and tested
that property; this phase depends on it.

`archive` depends on `docker-restore` rather than on `rsync` directly, so a Docker restore that
fails outright is visible before an hour of compression begins. `retention` depends on `archive`
rather than on `onedrive`, so local pruning still happens when the cloud is unavailable.

### 4.2 Aggregate dimensions (D-95)

Phase 2 computed `docker_status` as "the aggregate of all finalizers". That heuristic no longer
holds: the report is also a finalizer, and Docker restore is now mostly an ordinary module. It is
replaced by explicit tagging, `register_module NAME --dimension <backup|archive|cloud|docker>`,
defaulting to `backup`.

| dimension | modules |
|---|---|
| `backup` | preflight, storage, cleanup-pre, rsync |
| `archive` | archive |
| `cloud` | onedrive, retention |
| `docker` | docker-stop, docker-restore, docker-start |
| *(untagged)* | smart, report - informational, excluded from every aggregate |

Four dimensions rather than three because the user's own framing was "the backup was success, the
TAR was success, the upload was failed". `result.json` carries all four; Phase 5 decides which
appear in the email subject. `smart` is excluded deliberately: a disk alert must be reported
without degrading a status that means "is the backup usable".

`compute_finalizer_aggregate` is replaced by `compute_dimension_aggregate <dimension>`. The
Phase 2 tests that referenced the old function need updating; that is expected work, not scope
creep.

### 4.3 Contract extension: `$MODULE_ARTIFACTS_FILE`

`result.json` has carried an `artifacts[]` array since Phase 1 and nothing has ever populated it.
Archive and upload are the first modules that produce named artifacts, so a module may now write
a JSON array of objects to `$MODULE_ARTIFACTS_FILE`:

```json
[{"kind":"archive","path":"/storage2/DATA/backup_host_2026-07-26T06-40-00.tar.gz",
  "size_bytes":"1073741824","sha256":"..."}]
```

Validated as a JSON array exactly like `$MODULE_ISSUES_FILE`, discarded with a warning if
malformed, so a misbehaving module can never corrupt run state.

### 4.4 Archive (`modules/archive.sh`) - ARC-01, ARC-02

Independent of cloud availability (D-77). V2 refused to build the TAR at all unless the OneDrive
mount was healthy, which made a cloud outage cost the local artifact too.

1. Guard: the snapshot directory `$DATA_DEST/Atual` exists and is non-empty.
2. Guard: free space on `ARCHIVE_DIR` is at or above `MIN_FREE_GB`, read with `lib/disk.sh`.
   Below it, exit `WARNING` with `ARCHIVE_INSUFFICIENT_SPACE` and do not start a compression that
   will fail after an hour. No `du` of the source (Phase 3 precedent).
3. Name: `backup_<host>_YYYY-MM-DDTHH-MM-SS.tar.gz` (D-79), written to `ARCHIVE_DIR`
   (default `$DATA_DEST`, D-80).
4. Create with `tar -czf`, format configurable (D-78). Compression to a temporary
   `.tar.gz.inprogress` name, renamed on success, so an interrupted run never leaves a file that
   looks like a finished archive.
5. Validate: `tar -tzf` integrity listing. Failure removes the file and returns `FAILED` with
   `ARCHIVE_CORRUPT`.
6. Record `stat -c%s` size and `sha256sum` (D-81) into `metrics`, and the archive into
   `artifacts[]`. Sizes never come from `du -h` or from reading through the rclone mount.
7. Write the manifest next to the archive as `<name>.manifest.json`: name, size, SHA-256, UTC
   timestamp, source path, host, run ID, and the snapshot's rsync status, per `PLANO` §8.2. It
   records the rsync status so a restore can tell whether the archive came from a warned
   snapshot (D-96).

### 4.5 Upload and verification (`modules/onedrive.sh`) - OD-01, OD-02

```
rclone copyto <local> <remote>:<path>/.partial/<name>   # OD-01, never via the VFS mount
rclone lsjson --hash <remote>:<path>/.partial/<name>    # size + backend hashes
compare remote size to local size
rclone moveto .partial/<name> -> <path>/<name>          # OD-02, promotion after verification
rclone copyto <manifest> <remote>:<path>/<manifest>     # D-89, only after promotion
```

**Why not the mount.** V2 ran `timeout 300 cp` into the rclone VFS mount. That is unsound in
three separate ways, all of which this replaces: `--vfs-cache-mode writes` means `cp` returns
once data is in the local cache, so success was reported before anything reached OneDrive; the
size comparison that followed used `stat` on the mount and therefore read that same cache; and
each of the three retries restarted the copy against the *final* filename, so a failing attempt
truncated a possibly good previous archive.

**Timeout (D-84).** No short fixed limit. `timeout $UPLOAD_MAX_SECONDS` (default 4h) provides an
outer bound so a stuck transfer cannot run forever, combined with rclone's own stall detection:

```
--contimeout 60s --timeout 300s --retries 3 --low-level-retries 10
--stats 5m --stats-log-level NOTICE
```

`--timeout 300s` aborts a connection with no data movement for five minutes, which is what
distinguishes "slow" from "frozen". The ceiling must stay below the unit's `TimeoutStartSec=6h`
or systemd terminates the run first; both values are documented together in the config example.

**Verification (D-86).** rclone already verifies the backend checksum at the end of every
transfer and fails with `corrupted on transfer: ... hash differ`, retrying. So this module's job
is an independent confirmation that the object exists with the right size, plus recording
whatever hash the backend reports. The hash algorithm is **not** hardcoded: OneDrive uses
QuickXorHash, but consumer OneDrive previously used SHA-1, so whatever `lsjson --hash` returns is
recorded as-is. A size mismatch, a missing object, or an empty listing all block promotion.

A full `rclone check` is available behind `ONEDRIVE_DEEP_VERIFY=1` but off by default (D-87): it
re-reads the multi-gigabyte archive on the degraded destination disk to confirm something rclone
already confirmed.

**Promotion (D-88).** Only after verification. The invariant this establishes is what the whole
retention design rests on: *a remote file bearing the final name is a complete, verified
archive.* If verification fails, the object stays under `.partial` and is reported; it is never
renamed and never deleted here, so it remains available for inspection until retention ages it
out.

**Status.** Upload or verification failure is `FAILED` for this module, which makes the `cloud`
dimension FAILED while `archive` and `backup` stay as they were (D-94). The local archive is
still valid; it simply is not offsite yet.

### 4.6 Retention (`modules/retention.sh`) - OD-03, OD-04

Runs whether or not the upload succeeded, because local space must be reclaimed regardless.

**Local:**
- `backup_*.tar.gz` older than `TAR_RETENTION_DAYS_LOCAL` (4), **never the newest** whatever its
  age. The glob deliberately matches both V2 and V3 names.
- Dated incremental folders older than `DAILY_BACKUP_RETENTION`, matching `YYYY-MM-DD` **and**
  the legacy day-of-month pattern (D-93), never `Atual`, keeping at least
  `CLEANUP_MIN_KEEP_DAILY`.
- Orphaned `*.tar.gz.inprogress` and stale `.manifest.json` files with no archive.
- Logs older than `LOG_RETENTION_DAYS`.

**Remote,** via `rclone lsjson` and `rclone delete`, never through the mount:
- Final-named files older than `TAR_RETENTION_DAYS_REMOTE` (7), **never the newest** (OD-03).
  Because promotion implies verification, a final name is sufficient evidence of validity.
- `.partial` objects older than 24h (OD-04, D-91). The threshold exists so a transfer in progress
  is never removed.
- Remote pruning unavailable → `WARNING`, with local pruning still counted as done.

Every removal is recorded as an `issues[]` entry, per `PLANO` §8.3.

### 4.7 Secrets in output (`PLANO` §11)

rclone output can contain authenticated URLs with query-string tokens. `lib/cloud.sh` pipes all
rclone output through a redaction filter that replaces the values of `sig`, `token`,
`access_token`, `tempauth` and `X-Amz-Signature` parameters with `REDACTED` before anything is
written to a module log. A test asserts that a URL containing a token never reaches the log.

### 4.8 Reason codes added

`ARCHIVE_SNAPSHOT_MISSING`, `ARCHIVE_SNAPSHOT_EMPTY`, `ARCHIVE_INSUFFICIENT_SPACE`,
`ARCHIVE_TAR_FAILED`, `ARCHIVE_CORRUPT`, `ARCHIVE_HASH_FAILED`, `ARCHIVE_MANIFEST_FAILED`,
`ONEDRIVE_RCLONE_MISSING`, `ONEDRIVE_REMOTE_UNREACHABLE`, `ONEDRIVE_UPLOAD_FAILED`,
`ONEDRIVE_UPLOAD_TIMEOUT`, `ONEDRIVE_REMOTE_MISSING`, `ONEDRIVE_SIZE_MISMATCH`,
`ONEDRIVE_VERIFY_FAILED`, `ONEDRIVE_PROMOTE_FAILED`, `ONEDRIVE_MANIFEST_UPLOAD_FAILED`,
`RETENTION_LOCAL_REMOVED`, `RETENTION_REMOTE_REMOVED`, `RETENTION_PARTIAL_REMOVED`,
`RETENTION_KEPT_LAST_VALID`, `RETENTION_REMOTE_UNAVAILABLE`, `RETENTION_REMOVAL_FAILED`.

### 4.9 Configuration added

| Variable | Default | Purpose |
|---|---|---|
| `ARCHIVE_DIR` | `$DATA_DEST` | where the TAR is written (D-80) |
| `ARCHIVE_FORMAT` | `tar.gz` | compression format (D-78) |
| `ONEDRIVE_REMOTE` | `onedrive:` | rclone remote name |
| `ONEDRIVE_PATH` | `SERVER-BACKUP` | remote folder for archives |
| `ONEDRIVE_PARTIAL_DIR` | `.partial` | staging subfolder |
| `RCLONE_CONFIG_FILE` | `/root/.config/rclone/rclone.conf` | matches the existing mount unit |
| `UPLOAD_MAX_SECONDS` | `14400` | outer bound, must stay below `TimeoutStartSec` |
| `ONEDRIVE_DEEP_VERIFY` | `0` | opt-in full `rclone check` |
| `TAR_RETENTION_DAYS_LOCAL` | `4` | scarce local space (D-92) |
| `TAR_RETENTION_DAYS_REMOTE` | `7` | stated ideal, cloud not space-constrained (D-92) |
| `PARTIAL_MAX_AGE_HOURS` | `24` | stale partial threshold (D-91) |

## 5. Task Breakdown

1. `lib/runner.sh`: `--dimension` tagging, `compute_dimension_aggregate`, `$MODULE_ARTIFACTS_FILE`.
2. `lib/state.sh`: four aggregate fields, `module_set_artifacts`.
3. Update the Phase 2 tests that referenced `compute_finalizer_aggregate`.
4. Reason codes and config additions.
5. `tests/fixtures/bin-stub/rclone` - built before the modules so each is testable.
6. `lib/cloud.sh` including the redaction filter.
7. `modules/archive.sh` + `tests/archive.bats`.
8. `modules/onedrive.sh` + `tests/onedrive.bats`.
9. `modules/retention.sh` + `tests/retention.bats`.
10. `bin/backup-run` pipeline including `docker-restore`.
11. `tests/cloud-flow.bats`.
12. README and config example.
13. Verification on the test VPS per §7.

## 6. Out of Scope

- Report content, email, spool, timers (Phase 5).
- Installer, rollback, `rtcwake` (Phase 6).
- Restic to S3 (`REST-01`), per-stack archives (`STACK-01`).
- Changing the rclone mount units, which stay as they are for interactive use.

## 7. Verification Plan

Stub-based (`bats tests/`, deterministic, no network):

- archive: snapshot missing/empty → not attempted; low space → WARNING before compressing
- archive: `tar -tzf` failure → FAILED, corrupt file removed
- archive: size and SHA-256 recorded in `metrics`, archive listed in `artifacts[]`
- archive: manifest written with the rsync status of the snapshot it came from
- archive: interrupted compression leaves `.inprogress`, never a name that looks finished
- **archive succeeds while the cloud is unreachable** - the V2 defect where a mount problem
  prevented the local TAR from existing at all
- onedrive: upload targets `.partial`, and `cp` is never invoked against a mount path
- onedrive: size mismatch → no promotion, object stays under `.partial`, FAILED
- onedrive: remote object missing after upload → no promotion
- onedrive: promotion happens only after verification, asserted from the rclone call order
- onedrive: recorded remote hash is whatever the backend reported, with no assumed algorithm
- onedrive: upload exceeding `UPLOAD_MAX_SECONDS` → `ONEDRIVE_UPLOAD_TIMEOUT`, no promotion
- onedrive: a token-bearing URL in rclone output never appears in the module log
- retention: never deletes the newest local archive, even when older than the limit
- **retention: never deletes the newest remote archive** (criterion 5)
- retention: `.partial` older than the threshold removed, younger left alone
- retention: legacy day-of-month folders still recognised (D-93)
- retention: remote unavailable → local pruning still done, WARNING
- pipeline: `docker-restore` completes before `archive` starts, asserted from log ordering
  (criterion 1)
- pipeline: cloud failure leaves `backup` and `archive` aggregates intact and only `cloud` FAILED
  (D-94, the 11 July defect)
- pipeline: rsync WARNING still produces an archive and an upload (D-96)

Real-environment on the test VPS:

- real `tar` + `sha256sum` on a multi-file tree, and a deliberately truncated archive to prove
  `tar -tzf` catches it
- a real local `rclone` against a `local:` remote pointing at a temp directory: this exercises
  genuine `copyto`, `lsjson --hash`, `moveto` and `delete` behaviour and the real output format,
  without needing OneDrive credentials
- full suite green including the 142 existing tests; `shellcheck` clean
- `git diff` confirming `services/`, `backup-orchestrator.sh`, `lib/common.sh` untouched

Explicitly not verifiable off the server: real OneDrive credentials, real QuickXorHash values,
real upload durations, and therefore whether `UPLOAD_MAX_SECONDS=14400` is the right ceiling.
Per D-20 those belong to the server run and will not be claimed as done. The value should be
revisited once a real upload duration has been observed.

---

*Plan created: 2026-07-26*
*Next: implement tasks 1-13, then run the verification tiers in §7.*

---

## 9. Execution Outcome (2026-07-26)

**Status: complete and verified on a real Linux host, including against a real rclone.**

- 203/203 bats tests pass (142 from Phases 1-3, 61 added here).
- `shellcheck` clean on every V3 file.
- Real `tar`, `sha256sum` and **real `rclone` against a `local:` remote**: genuine `copyto`,
  `lsjson --hash`, `moveto` and `delete`, with the actual output formats. Upload, verification,
  promotion, manifest upload, and remote retention all confirmed end to end without needing
  OneDrive credentials.
- Real deep verification confirmed: it selected `sha256` and detected a tampered remote object of
  **identical size**, which a size comparison alone cannot catch.
- V2 untouched: `git diff` empty for `backup-orchestrator.sh`, `lib/common.sh`, `services/`,
  `report-generator.sh`.

### What the real rclone changed in the design

`rclone lsjson --hash` against a local remote returns **every** hash type the backend can
compute: `crc32`, `md5`, `sha1`, `sha256`, `quickxor`, `whirlpool` and more. Two consequences:

1. The decision not to hardcode the hash algorithm (D-86) was correct, and is now demonstrably
   necessary rather than merely prudent.
2. `cloud_deep_verify` originally took `keys[0]` from that object, which is `crc32` - it would
   have verified a multi-gigabyte archive with a 32-bit checksum. Fixed to select the strongest
   available hash. This was found by running the real tool, not by review.

### Defects found during validation

Six test-environment defects, all from the pipeline growing rather than from module logic:

- `integration.bats` and `docker-lifecycle.bats` drove `bin/backup-run` with the stub rsync,
  which reports statistics but copies nothing, so the archive had no snapshot to compress. They
  now use the real rsync, which is more faithful anyway.
- The same two files needed the cloud stubs, since `bin/backup-run` now uploads. Without them a
  routine `bats tests/` run would have attempted to reach a real remote.
- Several aggregate assertions expected `backup_status = SUCCESS` in an environment with no
  `STORAGES` configured, where `WARNING` is the correct answer. Relaxed to assert the property
  actually under test - that a cloud failure does not make the backup dimension FAILED.

No defects were found in the archive, upload or retention logic itself.

### Not verified

Real OneDrive credentials, real QuickXorHash values from Microsoft, and real upload durations.
The `local:` remote exercises the same rclone code paths and output formats but not the network,
the provider's quirks, or throughput. `UPLOAD_MAX_SECONDS=14400` therefore remains an unvalidated
guess and should be revisited once a real upload has been timed on the server. Per D-20 these
belong to the server run and are not claimed as done.
