# Phase 3: Local Backup Flow - Discussion Log

> **Audit trail only.** Do not use as input to planning, research, or execution agents.
> Decisions are captured in CONTEXT.md; this log preserves the alternatives considered.

**Date:** 2026-07-26
**Phase:** 3-Local Backup Flow
**Areas discussed:** Rsync result classification, fsck before mount, emergency cleanup, free-space check, daily folder naming, storage criticality, SMART placement, config location, clock validation

---

## Rsync Result Classification

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Failure detection | Exit code plus rsync's own diagnostic lines; text search for "error\|failed" (V2); exit code only | Exit code plus rsync's own diagnostic lines |
| Exit 23 (partial transfer) | WARNING, snapshot still valid; FAILED, skip artifacts | WARNING with the failing paths identified |
| Log verbosity | `--stats` and the structured stats block; `--progress` with line counting (V2) | `--stats` |

**User's choice:** What is valid has to be verified so the error log can be raised correctly.

**Notes:** This reframed the question. The point is not picking a status for exit 23 in the abstract, but making the module identify which files actually failed, so the report says something true and specific. rsync's own messages are recognisable (`rsync:` / `rsync error:` prefixes) and are therefore parsed, while arbitrary text in the transfer log is not — that is what produced V2's false positives from filenames like `error.log`. Exit 24 (source files vanished during transfer) is normal on a live system and is a WARNING, never a failure.

---

## fsck Before Mount

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| `fsck.ext4 -y` in the backup path | Remove it; replace with informational `fsck -n`; keep as-is | Keep as-is |

**User's choice:** It saves them from many basic disk problems and is necessary before mounting. Some disks currently show alerts and buying a replacement is not possible right now, so they will be used until they cannot be used any more.

**Notes:** The recommendation had been to remove it, on the grounds that `-y` auto-repairs without review and the disks already show pending sectors and CRC errors. The user's operational reality overrides that. Compensating measure adopted instead: fsck's exit code is captured and classified structurally rather than discarded, so code 4 ("uncorrected errors remain") becomes a visible warning in the report rather than a line buried in a log. fsck's outcome alone never aborts the backup.

---

## Emergency Cleanup Inside Rsync

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Space-driven deletion | Move to cleanup-pre and never delete the last valid backup; keep inside rsync | Move to cleanup-pre |

**User's choice:** Agreed.

**Notes:** V2 ran `find ... -mtime +3 -exec rm -rf {}` inside the rsync step with no guarantee that a valid backup survived. The rsync module no longer deletes anything.

---

## Free-Space Check

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Space requirement | Absolute `MIN_FREE_GB` read with `df`; 1.5x the `du` of the source (V2) | Absolute threshold |

**User's choice:** Do it.

**Notes:** `du` on the source walks the whole tree with no timeout and was the shape of call that previously hung the report generator. Requiring 1.5x the source size is also the wrong model for an incremental destination, where only deltas and the backup directory grow. No threshold value was specified, so a default is chosen and flagged for confirmation once the real capacity of storage2 is known.

---

## Daily Folder Naming

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| `--backup-dir` name | Day of month (V2); `YYYY-MM-DD` | `YYYY-MM-DD` |

**User's choice:** Make the name clearer.

**Notes:** The recommendation had been to keep the day-of-month scheme in this phase to avoid changing restore habits and the engine at the same time. The user preferred clarity. Consequence to carry forward: retention in Phase 4 must match the new pattern and still recognise the legacy day-number folders that already exist on the server.

---

## Storage Criticality

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Which storage failure blocks rsync | Only the rsync destination disk; any critical-flagged disk (V2 `exit 1`) | Only the destination disk |

**User's choice:** Agreed.

---

## SMART Placement

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| When SMART runs | Before docker-stop, outside the downtime window; after rsync | Before docker-stop |
| Can SMART block the run | Never; only when the overall health check fails | Never |

**User's choice:** It can run before, but it must not prevent the service from running.

---

## Config Location

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Where V3 reads config | Own loader with `/etc/backup-system/` and repo fallback; share V2's file; compatibility shim | Own loader, no V2 shim |

**User's choice:** Again, V3 is not going to be deployed until it is ready, so there is no need to chase solutions against V2.

**Notes:** This settles it as a clean-slate loader. No coexistence handling, no reuse of `lib/common.sh`'s behaviour of calling `exit` when the config file is missing, which the runner forbids anyway.

---

## Clock Validation

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Invalid system time | Bounded NTP wait, then fail preflight while still running Docker recovery and the report | Proceed regardless; fail the whole run |

**User's choice:** OK.

**Notes:** No wait duration was specified, so the proposed 120 seconds is adopted as a configurable default.

---

## Agent's Discretion

- Exact parsing of rsync's diagnostic lines and the cap on how many per-file issues are recorded.
- Stub design for `smartctl`, `mount`, `blkid`, `fsck`, and `df` in tests.
- The `MIN_FREE_GB` default value, pending real capacity figures.
- Internal layout of the config loader.

## Deferred Ideas

- Replacing `fsck -y` with a review-first workflow, once disk replacement becomes possible.
- Database-aware quiescing/dumps before the snapshot (`STACK-01`).

---

## `--ignore-errors` With `--delete` (raised during planning)

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| `--ignore-errors` | Keep V2 behaviour; remove so rsync's deletion interlock applies | Remove |

**User's input:** Keep current behaviour in principle, but the explanation suggests it is important not to have it. Also corrected a factual premise: the backup destination disk is the one with alerts; the source disk is healthy.

**Notes:** The item had been raised on the assumption that the degraded disks were on the source side, where a read error could cause the corresponding backup copy to be deleted. That premise was wrong, which makes the original scenario unlikely and lowers the urgency. The flag is still removed, on cost asymmetry: it only disables a protective default that almost never fires with a healthy source, and removing it costs nothing more than postponing deletions to the next clean run. The correction shifts attention to destination write errors as the real hardware risk, which strengthens the case for the per-file error reporting and for surfacing destination fsck/SMART findings in the report.
