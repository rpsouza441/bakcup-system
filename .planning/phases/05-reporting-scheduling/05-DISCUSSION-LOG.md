# Phase 5: Integrated Reporting and Scheduling - Discussion Log

> **Audit trail only.** Do not use as input to planning, research, or execution agents.
> Decisions are captured in CONTEXT.md; this log preserves the alternatives considered.

**Date:** 2026-07-26
**Phase:** 5-Integrated Reporting and Scheduling
**Areas discussed:** Email subject shape and severity tuning, missed-run detection, report format and location, spool and retry, webhook, scheduling command, disabling V2

---

## Email Subject Shape and Severity Tuning

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Subject shape | All four dimensions always; overall tag plus only the non-SUCCESS dimensions; two dimensions with cloud folded in | Overall tag plus only what is not SUCCESS |
| Severity source | Fixed mapping from statuses; operator-tunable list of acknowledged codes | Operator-tunable |

**User's choice:** Agreed with the shorter subject, but needs to be able to define the thresholds, because if something sets the status to failed and it is a known condition, the alert loses its purpose.

**Notes:** This is alert fatigue, and it is a live risk here: the destination disks carry permanent SMART alerts and `fsck` code 4 can recur on every run, so a subject screaming failure daily would stop being read. The resolution separates two things that V2 conflated: what escalates the subject, and what appears in the report. Acknowledged reason codes stop escalating severity but are still printed, in a section labelled as known conditions. Suppressing them from the body was rejected outright: hiding a failing disk is the opposite of what this system exists for. A refinement where an acknowledged condition re-escalates if its numeric value worsens was noted as a future idea rather than built now.

---

## Detecting a Run That Never Happened

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Missed run | Minimal watchdog timer now; record as a known gap for later | Minimal watchdog now |

**User's input:** Answered about scheduling rather than the watchdog: the backup used to run when the machine powered on, and should now be defined by a fixed hour.

**Notes:** The watchdog question was therefore left effectively unanswered, and the agent decided to include it, flagged so it can be dropped. The reasoning: `Persistent=false` is correct, but it means a host that boots after the scheduled time produces neither a backup nor an email, and silence is indistinguishable from success. This server has a history of booting around 03:00 instead of its expected time, so the scenario is not hypothetical. `PLANO_BACKUP_V3.md` §11.3 anticipates a watchdog but no requirement covers it.

---

## Report Format

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Format | Plain text; simple HTML | Plain text |

**User's choice:** OK.

**Notes:** HTML remains `REP2-01`, after the text report is stable. Plain text reads anywhere and is easy to compare day to day.

---

## Report Location

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Where reports live | Run directory plus a copy in REPORT_DIR; run directory only; REPORT_DIR only (V2) | Run directory plus a copy |

**User's choice:** OK.

**Notes:** V2 wrote `backup_report_YYYYMMDD.txt`, so a second run on the same day overwrote the first. Keeping the report beside the `result.json` that produced it means the two never separate.

---

## Spool and Retry

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Spool location | `/var/lib/backup-system/spool/`; `/var/spool/backup-system/` | `/var/lib/backup-system/spool/` |
| Retry interval | 15 minutes | 15 minutes |
| Give up after | 24 hours with a log entry | 24 hours |

**User's choice:** OK.

---

## Webhook

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Webhook fallback | Keep as optional secondary channel; drop it | Drop it |

**User's input:** Asked whether one exists, and said that if so, it is not used.

**Notes:** The recommendation had been to keep it, on the grounds that a second channel is most valuable exactly when SMTP is down. The user does not use it, so it is dropped: unused delivery code is surface area without value, and `WEBHOOK_URL` leaves the configuration example.

---

## Scheduling

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Trigger | `backup.timer` at a configured hour; boot-enabled service (V2) | Timer at a configured hour |
| Applying the schedule | `bin/backupctl apply-config` writing a systemd drop-in; hand-edited unit files | `backupctl apply-config` |

**User's choice:** Wants it implemented at a scheduled time and not at boot.

**Notes:** The user did not address the tool directly, so the agent kept it: hand-editing unit files is how schedules get typed wrong, and `PLANO_BACKUP_V3.md` §6.1 asks for exactly this command with `systemd-analyze calendar` validation.

---

## Disabling V2

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| When V2 is disabled | Repo units change now, `systemctl disable` at deployment; disable during this phase | Repo now, disable at deployment |

**User's choice:** Disabling V2 will be necessary when V3 is deployed.

**Notes:** Confirms the split. Phase 5 changes the unit files in the repository and documents what must be disabled; the running production server keeps its installed V2 copies until the deployment step in Phase 6. Two things must be disabled then: boot execution of `backup.service`, and `backup-report.timer`, which would otherwise deliver a second, log-derived email alongside the integrated one.

---

## Report Content

**User's choice:** Looks good.

**Notes:** The proposed content is all already present as structured data in `result.json`, so the report is formatting rather than inference - which is the whole point of REP-01.

---

## Agent's Discretion

- Exact rendering and column layout of the text report.
- Spool entry file format.
- Watchdog implementation details and its own reason codes.
- Whether the report module renders and sends, or renders and delegates sending.

## Deferred Ideas

- Re-escalating an acknowledged condition when its numeric value worsens, for example when pending sector counts grow.
- Simple HTML rendering (`REP2-01`).
- Monthly restore-test evidence in the report (`REP2-02`).
