# Phase 5: Integrated Reporting and Scheduling - Context

**Gathered:** 2026-07-26
**Status:** Ready for planning

<domain>
## Phase Boundary

Make the daily status truthful and make execution happen at a chosen hour rather than at boot. In scope: a report rendered from `result.json` instead of inferred from logs, email as a mandatory finalizer that runs for every outcome including failures and skips, a spool with retry when SMTP fails, `backup.timer` with the hour taken from configuration, a command that applies that schedule safely, and a minimal watchdog for a run that never happened.

Out of scope: `rtcwake`, power cycle, installer, rollback, and the seven-day production validation (Phase 6). HTML rendering (`REP2-01`) and restore-test evidence (`REP2-02`) stay in v2 requirements. The actual `systemctl disable` of V2's units happens at deployment, not here.

</domain>

<decisions>
## Implementation Decisions

### Email Subject and Severity
- **D-97:** The subject carries an overall tag plus only the dimensions that are not `SUCCESS`, for example `[WARN] Backup srv 26/07 - CLOUD:FAILED`. On a clean day it stays short; on a bad day the problem is visible without opening the message. All four dimensions appear in full in the body.
- **D-98:** Severity is operator-tunable through a configured list of acknowledged reason codes. The rationale is the user's: if a known condition sets the status to failed, the alert loses its purpose. This is a live risk here, because the destination disks carry permanent SMART alerts and `fsck` code 4 can recur on every run, so a subject screaming failure daily would stop being read.
- **D-99:** Acknowledged codes are suppressed **only** in the subject and severity computation, never in the report body. They are printed in a clearly labelled section for known conditions. Hiding them from the body was rejected outright: concealing a failing disk is the opposite of what this system exists to do.
- **D-100:** Re-escalating an acknowledged condition when its numeric value worsens, for instance when pending sector counts grow, is a noted future idea and is not built now.

### Missed-Run Detection
- **D-101:** A minimal watchdog is included: a timer that checks whether a run happened within an expected window and reports if none did. `Persistent=false` is correct, but it means a host that boots after the scheduled hour produces neither a backup nor an email, and silence is indistinguishable from success. This server has a history of booting around 03:00 rather than its expected time, so the scenario is not hypothetical. Anticipated by `PLANO_BACKUP_V3.md` §11.3 but covered by no requirement; this is the agent's decision and is easy to drop.

### Report Rendering
- **D-102:** The report is rendered from `result.json` only. No log grepping, no inference from text (REP-01). Everything the report needs already exists as structured data, so this phase is formatting rather than analysis.
- **D-103:** Plain text in this version. HTML is `REP2-01`, to be considered after the text report is stable; plain text reads in any client and is easy to compare day to day.
- **D-104:** The report is written to `<run_dir>/report.txt` alongside the `result.json` that produced it, with a `latest` pointer, plus a copy in `REPORT_DIR`. V2 wrote `backup_report_YYYYMMDD.txt`, so a second run on the same day silently overwrote the first.
- **D-105:** Report content: run ID, times and duration, the four dimensions, a per-module table including the reason each `SKIPPED` module was skipped, containers captured/stopped/restored/failed by name, the real rsync exit code and statistics, archive name/size/SHA-256, remote size/hash and verification outcome, SMART alerts per device, `fsck` findings, free space, and log paths.

### Email Delivery
- **D-106:** Email is a mandatory finalizer that runs for success, warning, failure and skipped outcomes (REP-02), registered after Docker restore so that on a signal the containers come back first and a partial report is attempted afterwards, per `PLANO_BACKUP_V3.md` §10.
- **D-107:** SMTP failure writes a spool entry to `/var/lib/backup-system/spool/`, retried every 15 minutes by its own small timer, abandoned after 24 hours with a log entry. Beyond a day the information is stale and the next day's report is worth more.
- **D-108:** The webhook fallback is dropped. It exists in V2 but the user does not use it; unused delivery code is surface area without value, and `WEBHOOK_URL` leaves the configuration example.
- **D-109:** The recipient and SMTP settings continue to live outside Git, loaded through the V3 config resolution order established in Phase 3.

### Scheduling
- **D-110:** Execution moves to `backup.timer` with the hour taken from configuration, default 06:30, `Persistent=false` (SCH-01, SCH-02). Boot execution is removed by dropping `WantedBy=multi-user.target` from `backup.service`, which closes the question D-43 left open.
- **D-111:** `bin/backupctl apply-config` validates the configured expression with `systemd-analyze calendar`, writes `/etc/systemd/system/backup.timer.d/schedule.conf`, runs `daemon-reload`, and restarts only the timer. Hand-editing unit files is how schedules get typed wrong. The repository ships only an example value; the real schedule lives in configuration.

### Retiring V2
- **D-112:** Phase 5 changes the unit files in the repository and documents what must be disabled. The actual `systemctl disable` happens when V3 is deployed, per the user: disabling V2 will be necessary at that point. Two things must be disabled then: boot execution of `backup.service`, and `backup-report.timer`, which would otherwise deliver a second, log-derived email alongside the integrated one (SCH-03).

### Agent's Discretion
- Exact rendering and column layout of the text report.
- Spool entry file format.
- Watchdog implementation details and its reason codes.
- Whether the report module renders and sends, or renders and delegates sending.

</decisions>

<canonical_refs>
## Canonical References

**Downstream agents MUST read these before planning or implementing.**

### Product and Architecture
- `PLANO_BACKUP_V3.md` - §10 in full, including the specific defects observed in the 11 July report and the SIGTERM ordering requirement; §6.1 schedule as configuration applied through a drop-in, and §6.2 the clock caveat; §11.2 logging rules including redaction and ISO 8601; §11.3 the daily health checks a watchdog should make; §15 test matrix rows for email failure and for local success with cloud failure.
- `.planning/REQUIREMENTS.md` - REP-01..03, SCH-01..03, TEST-04.
- `.planning/ROADMAP.md` - Phase 5 goal, success criteria, expected files.
- `.planning/phases/05-reporting-scheduling/05-DISCUSSION-LOG.md` - alternatives considered (audit only, not planning input).

### Completed Foundation (Phases 1-4, verified on a real host)
- `lib/state.sh` - the `result.json` schema the report reads: per-module status, reason codes, `issues[]`, `metrics`, `artifacts`, and the four `aggregate` dimensions.
- `lib/runner.sh` - the module contract and `--dimension` tagging; the report module replaces the current `report-placeholder` finalizer.
- `lib/config.sh` - config resolution order and defaults, where the new report settings belong.
- `lib/cloud.sh::cloud_redact` - the existing precedent for keeping credentials out of anything persisted.
- `modules/docker-start.sh` and `bin/docker-recover` - the finalizer that must run before the email one.
- `.planning/phases/04-archive-onedrive/04-PLAN.md` §9 - why running the real tool matters; the same discipline applies to `msmtp` and `systemd-analyze`.

### Brownfield Code Being Replaced
- `report-generator.sh` - the log-grepping report, its status logic, and its email dispatch.
- `services/report/analyze-backup.sh` - where `TAR: OK` is decided from the local TAR alone, and where `DOCKER_STATUS` comes from matching log phrases.
- `services/report/analyze-smart.sh`, `analyze-rsync.sh`, `analyze-disk.sh` - the analysers whose job disappears once state is structured; `analyze-disk.sh` is the `df`/`du` timeout risk.
- `services/report/send-email.sh` - the `msmtp` invocation worth reusing, and the webhook being dropped.
- `systemd/backup-report.service` and `backup-report.timer` - the separate 09:00 report to be retired.
- `systemd/backup.service` - `WantedBy=multi-user.target` to be removed.

</canonical_refs>

<code_context>
## Existing Code Insights

### Specific V2 Report Defects This Phase Must Fix
All of these are visible in the current code:
- `report-generator.sh::find_today_logs` reconstructs state by globbing the day's log files and grepping them, so the report describes what the logs happened to say rather than what the run did (REP-01).
- `services/report/analyze-backup.sh` sets `TAR_STATUS` from the local TAR's existence, which is how the 11 July report showed `TAR: OK` while the upload had failed; and derives `DOCKER_STATUS` by matching Portuguese log phrases.
- `determine_overall_status` never lowers `OVERALL_STATUS` for `BACKUP_STATUS=WARNING`, so a warned backup was summarised as a clean success.
- `analyze-disk.sh` runs `df`/`du` with no timeout, including against rclone mounts - the likely cause of report runs that stalled after printing "Gerando relatório...".
- `set -e` at the top means an analyser failing mid-way ends generation before the email is ever sent.
- Log lines carry no per-line timestamp, making it hard to correlate which execution stalled.
- The report runs from its own 09:00 timer, hours after the backup, so a failure is reported late and only if that timer fires.

### Reusable Assets
- The `msmtp` invocation and header construction in `services/report/send-email.sh`.
- The overall shape of the executive-summary-then-details layout, which is genuinely readable.
- `REPORT_RETENTION_DAYS` and the report pruning already in place.

### Integration Points
- The report module replaces the `report-placeholder` finalizer in `bin/backup-run`, registered after `docker-start`.
- It reads only `<run_dir>/result.json`; the run directory and log paths arrive through the exported run context.
- The spool retry and the watchdog are separate systemd units, not part of the run.
- `bin/backupctl` is new and is the first operator-facing command besides `backup-run`.

</code_context>

<specifics>
## Specific Ideas

- What escalates the subject and what appears in the report are two different questions. V2 conflated them; separating them is what makes a daily email worth reading on a server with known hardware faults.
- Silence must never be a status. A run that did not happen has to produce a message.
- The report is formatting, not analysis. If something cannot be rendered from `result.json`, the fix belongs in the module that should have recorded it.

</specifics>

<deferred>
## Deferred Ideas

- Re-escalating an acknowledged condition when its numeric value worsens.
- Simple HTML rendering (`REP2-01`).
- Monthly restore-test evidence in the report (`REP2-02`).
- Richer watchdog checks from `PLANO_BACKUP_V3.md` §11.3, such as asserting at least one validated remote artifact exists.

</deferred>

---

*Phase: 5-Integrated Reporting and Scheduling*
*Context gathered: 2026-07-26*
