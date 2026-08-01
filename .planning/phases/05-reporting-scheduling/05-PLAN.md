# Phase 5: Integrated Reporting and Scheduling - Plan

**Created:** 2026-07-26
**Status:** Ready for implementation
**Requirements covered:** REP-01, REP-02, REP-03, SCH-01, SCH-02, SCH-03, TEST-04

> Inputs: `05-CONTEXT.md` (decisions D-97..D-112), `05-DISCUSSION-LOG.md`,
> `PLANO_BACKUP_V3.md` §6.1, §10, §11.2, §11.3, §15, the V2 report chain being replaced,
> and the Phase 1-4 contracts.

---

## 1. Phase Goal (recap)

Make the daily status truthful and move execution to a chosen hour instead of boot. The report
becomes formatting of `result.json` rather than inference from logs, email runs for every
outcome, SMTP failure spools for retry, and a missed run stops being silent.

## 2. Success Criteria (from ROADMAP.md, verbatim contract)

1. Report reads `result.json` and no longer relies on grepping daily logs.
2. Email runs for success, warning, failure, and skipped modules.
3. SMTP failure writes a retryable spool entry.
4. `backup.timer` replaces boot-enabled backup execution.
5. Old `backup-report.timer` is disabled in the install path after integrated reporting works.

## 3. Deliverables / File Map

```
lib/report.sh                     # render the text report from result.json
lib/severity.sh                   # effective severity, acknowledged-code handling
lib/notify.sh                     # msmtp delivery and the spool
modules/email.sh                  # finalizer replacing report-placeholder
bin/backupctl                     # apply-config, status, flush-spool
bin/backup-watchdog               # missed / stale run detection
systemd/backup.service            # MODIFIED: drop WantedBy, closing D-43
systemd/backup.timer              # NEW
systemd/backup-mail-retry.{service,timer}   # NEW
systemd/backup-watchdog.{service,timer}     # NEW
config/report.conf.example        # MODIFIED: acknowledged codes, spool, drop WEBHOOK_URL
config/backup.conf.example        # MODIFIED: BACKUP_ON_CALENDAR
lib/config.sh                     # MODIFIED: report/schedule defaults
lib/reason-codes.sh               # MODIFIED: REPORT_*, EMAIL_*, WATCHDOG_* codes
bin/backup-run                    # MODIFIED: real email finalizer
tests/fixtures/bin-stub/{msmtp,systemd-analyze,systemctl}
tests/severity.bats
tests/report.bats
tests/email.bats
tests/backupctl.bats
tests/watchdog.bats
tests/report-flow.bats
```

`report-generator.sh`, `services/report/*`, `systemd/backup-report.*` are left in place and
untouched; they stop being used at deployment (D-112).

## 4. Design Details

### 4.1 Severity, and what it is allowed to hide (`lib/severity.sh`)

The heart of the phase. Two questions that V2 conflated get separated: what escalates the
subject, and what appears in the report.

`REPORT_ACKNOWLEDGED_CODES` is a space-separated list of reason codes the operator has seen and
accepted, for example `"STORAGE_FSCK_UNCORRECTED SMART_DEVICE_ALERT"`.

**Downgrade rule.** For severity purposes only, a module's status is treated as `SUCCESS` if and
only if its primary `reason_code` is acknowledged **and** every code in its `issues[]` is
acknowledged. A module with a mix keeps its real status: acknowledging "this disk has bad
sectors" must not also silence "and the mount failed".

**Effective severity** is then the worst of the four dimensions after downgrades, mapped to a
tag: `SUCCESS -> [OK]`, `WARNING -> [WARN]`, `FAILED -> [ERROR]`.

**What acknowledgement may never do (D-99).** The body always prints the real statuses. When a
downgrade happened, the report states so explicitly, in a section listing each suppressed finding
and the code that suppressed it. An operator must be able to see that severity was reduced and
why; otherwise the mechanism becomes a way to lose a failing disk.

This generalises V2's `SMART_ALERT_LEVEL`, which already expressed the same intent with three
fixed levels. The migration is documented: `SMART_ALERT_LEVEL="INFO"` is equivalent to adding
`SMART_DEVICE_ALERT` to the acknowledged list.

### 4.2 Subject line (D-97)

```
[OK]    Backup srv1422387 26/07
[WARN]  Backup srv1422387 26/07 - CLOUD:FAILED
[ERROR] Backup srv1422387 26/07 - BACKUP:FAILED DOCKER:FAILED
```

Only dimensions that are not effectively `SUCCESS` are named, so a clean day stays short and a
bad day shows the problem without opening the message. All four always appear in the body.

### 4.3 Report rendering (`lib/report.sh`) - REP-01

Reads `<run_dir>/result.json` and nothing else. No globbing of logs, no grepping, no `du`, no
`df` against an rclone mount. If something cannot be rendered from state, the fix belongs in the
module that should have recorded it.

Body in Portuguese, matching the existing reports the operator reads; reason codes stay in
English so they remain greppable and match the catalog.

Sections, per D-105:

1. Header: host, run ID, start, end, duration.
2. Executive summary: the four dimensions with their real statuses, then the effective overall
   status, plus a line noting a downgrade if one occurred.
3. Per-module table: name, status, duration, reason code. Every `SKIPPED` module shows which
   dependency caused it.
4. Docker: captured, restored, and failed containers **by name**, from `issues[]` and `metrics`.
5. Rsync: real exit code and the `--stats` figures; files that failed individually, if any.
6. Archive: name, size, SHA-256.
7. Cloud: remote path, local and remote sizes, the recorded remote hash, verification outcome.
8. SMART: per device, with the specific attribute values.
9. `fsck` findings per disk.
10. Free space.
11. Known conditions that did not escalate severity (see §4.1).
12. Log and artifact paths.

Written to `<run_dir>/report.txt`, copied to `REPORT_DIR`, with a `latest` pointer (D-104).
Reports older than `REPORT_RETENTION_DAYS` are pruned from `REPORT_DIR`.

### 4.4 Delivery and spool (`lib/notify.sh`) - REP-02, REP-03

Reuses V2's `msmtp` invocation and header construction, which is sound. The webhook is dropped
(D-108).

- `notify_send SUBJECT BODY_FILE` pipes headers plus body to `msmtp`.
- On any failure, `notify_spool` writes `<SPOOL_DIR>/<epoch>-<run_id>.mail` containing the
  subject, recipient and body, so the retry needs no other state.
- `notify_flush_spool` walks the spool oldest first, retries each, removes on success, and
  discards entries older than `SPOOL_RETRY_MAX_AGE_HOURS` (24) with a log entry. Beyond a day the
  content is stale and the next report is worth more.

The spool directory lives under `/var/lib/backup-system/spool/`, with the rest of the durable
state.

### 4.5 Email module (`modules/email.sh`) - REP-02

Replaces the `report-placeholder` finalizer, registered **after** `docker-start` so that on a
signal the containers are restored first and a partial report is attempted afterwards, per
`PLANO` §10 (D-106).

| outcome | status |
|---|---|
| rendered and sent | `SUCCESS` |
| rendered, send failed, spooled | `WARNING` with `EMAIL_SPOOLED` |
| could not render the report at all | `FAILED` with `REPORT_RENDER_FAILED` |

Tagged `--dimension none`: whether the email got out says nothing about whether the backup is
usable, and letting it degrade `backup_status` would misreport a good backup. The spool and the
watchdog are what cover a failed delivery.

The module runs for every outcome, including a run where everything failed and one where modules
were skipped — that is the requirement, and it is also when the report matters most.

### 4.6 Scheduling (SCH-01, SCH-02)

`systemd/backup.service` loses `WantedBy=multi-user.target`, so it can no longer be pulled in at
boot. This closes the question D-43 deferred.

`systemd/backup.timer`:

```ini
[Timer]
OnCalendar=*-*-* 06:30:00
Persistent=false
AccuracySec=1min
RandomizedDelaySec=0
Unit=backup.service
```

`Persistent=false` is deliberate: a host that boots after the hour must not immediately start a
backup. The consequence — silence when a run is missed — is what §4.8 exists for.

The shipped `OnCalendar` is only a default. The real schedule comes from `BACKUP_ON_CALENDAR` in
configuration, applied as a drop-in by `backupctl` (D-111), so the repository never carries a
site-specific time.

### 4.7 `bin/backupctl`

Three subcommands, no more:

- **`apply-config`** — validates `BACKUP_ON_CALENDAR` with `systemd-analyze calendar`, refuses to
  write anything if it does not parse, then writes
  `/etc/systemd/system/backup.timer.d/schedule.conf`, runs `daemon-reload`, and restarts *only*
  the timer. Validating before writing is the point: a mistyped calendar expression that silently
  never fires is indistinguishable from a working schedule.
- **`status`** — prints the last run's summary from `latest/result.json`, for checking without
  waiting for email.
- **`flush-spool`** — retries spooled mail; this is what the retry timer calls.

### 4.8 Watchdog (`bin/backup-watchdog`) - D-101

Three checks, all cheap, all reading existing state:

1. **No recent run.** The newest run's `started_at` is older than `WATCHDOG_MAX_AGE_HOURS`
   (default 26, a day plus slack), or there is no run at all.
2. **Stale run.** The newest run is still `RUNNING` after `WATCHDOG_STALE_RUN_HOURS` (default 8),
   which means a run died without its trap firing.
3. **Pending Docker capture.** `/run/backup-system/docker-running.list` exists while no run is
   active, which means containers may be stopped right now. This is the highest-value check for
   the money and reuses the Phase 2 state file.

Any finding sends mail through `lib/notify.sh`, so a watchdog alert spools like any other.

`systemd/backup-watchdog.timer` uses **`Persistent=true`**, unlike `backup.timer`. That
asymmetry is intentional: the backup must not fire late, but the check for "did the backup
happen" absolutely must run even if the host was down at its scheduled time.

### 4.9 Reason codes added

`REPORT_RENDER_FAILED`, `REPORT_STATE_MISSING`, `REPORT_SEVERITY_DOWNGRADED`,
`EMAIL_SENT`, `EMAIL_SPOOLED`, `EMAIL_MSMTP_MISSING`, `EMAIL_NO_RECIPIENT`,
`EMAIL_SPOOL_EXPIRED`, `EMAIL_SPOOL_WRITE_FAILED`,
`WATCHDOG_NO_RECENT_RUN`, `WATCHDOG_RUN_STALE`, `WATCHDOG_DOCKER_STATE_PENDING`,
`SCHEDULE_INVALID_CALENDAR`, `SCHEDULE_APPLIED`.

### 4.10 Configuration

`config/report.conf.example`:

| Variable | Default | Purpose |
|---|---|---|
| `EMAIL` | *(example)* | recipient; stays out of Git |
| `EMAIL_FROM` | `backup@localhost` | From header |
| `REPORT_DIR` | `/var/log/backup-system/reports` | copy location |
| `REPORT_RETENTION_DAYS` | 30 | report pruning |
| `REPORT_ACKNOWLEDGED_CODES` | `""` | codes that do not escalate the subject (D-98) |
| `SPOOL_DIR` | `/var/lib/backup-system/spool` | spooled mail |
| `SPOOL_RETRY_MAX_AGE_HOURS` | 24 | when to give up |
| `WATCHDOG_MAX_AGE_HOURS` | 26 | "no run happened" threshold |
| `WATCHDOG_STALE_RUN_HOURS` | 8 | "run never finished" threshold |
| *removed* | | `WEBHOOK_URL`, `SMART_ALERT_LEVEL` (superseded by acknowledged codes) |

`config/backup.conf.example` gains `BACKUP_ON_CALENDAR="*-*-* 06:30:00"`.

### 4.11 Retiring V2 (SCH-03, D-112)

This phase changes the repository and documents the two commands the deployment must run:

```bash
systemctl disable backup.service        # no longer starts at boot
systemctl disable --now backup-report.timer   # would send a second, log-derived email
systemctl enable --now backup.timer
```

The running production server keeps its installed V2 copies until then. The README gains this as
an explicit checklist, because forgetting the second line means two contradictory emails a day.

## 5. Task Breakdown

1. Reason codes and configuration additions.
2. Command stubs: `msmtp`, `systemd-analyze`, `systemctl`.
3. `lib/severity.sh` + `tests/severity.bats` — built first, since it is the phase's core logic.
4. `lib/report.sh` + `tests/report.bats`.
5. `lib/notify.sh` + spool tests inside `tests/email.bats`.
6. `modules/email.sh` + `tests/email.bats`.
7. `bin/backupctl` + `tests/backupctl.bats`.
8. `bin/backup-watchdog` + `tests/watchdog.bats`.
9. systemd units: `backup.timer`, `backup.service` change, mail-retry and watchdog pairs.
10. `bin/backup-run`: real email finalizer.
11. `tests/report-flow.bats` (pipeline level).
12. README: severity tuning, schedule changes, the deployment checklist.
13. Verification on the test VPS per §7.

## 6. Out of Scope

- `rtcwake`, power cycle, installer, rollback, seven-day validation (Phase 6).
- HTML rendering (`REP2-01`), restore-test evidence (`REP2-02`).
- Re-escalating an acknowledged condition when it worsens numerically (D-100).
- Richer watchdog checks such as asserting a validated remote artifact exists.

## 7. Verification Plan

Stub-based (`bats tests/`, deterministic, no mail leaves the host):

- severity: an acknowledged code downgrades the subject but the real status is still reported
- severity: **a module with one acknowledged and one unacknowledged code is not downgraded** —
  acknowledging bad sectors must not silence a failed mount
- severity: the effective status is the worst dimension after downgrades
- severity: an empty acknowledged list changes nothing
- report: rendered entirely from a fixture `result.json`; no log file is read
- report: `SKIPPED` modules show the dependency that caused them
- report: failed containers appear by name
- report: rsync exit code and statistics appear as recorded, not re-derived
- report: a downgrade is stated explicitly, with the suppressing code named
- report: **an acknowledged SMART alert still appears in the body** (D-99)
- email: sent successfully → `SUCCESS`
- email: `msmtp` failing → `WARNING`, spool entry written with subject, recipient and body
- email: `msmtp` missing → spooled, not lost
- email: no recipient configured → `FAILED` with a clear code, nothing spooled
- email: runs when every other module failed, and when modules were skipped (REP-02)
- email: does not affect `backup_status` (dimension `none`)
- spool: `flush-spool` sends oldest first and removes on success
- spool: entries older than the limit are discarded with a log entry
- backupctl: an invalid calendar expression is refused and **no drop-in is written**
- backupctl: a valid expression writes the drop-in and restarts only the timer
- watchdog: no run at all → alert; a recent run → silence
- watchdog: a run stuck at `RUNNING` → alert
- watchdog: a pending Docker capture file → alert
- units: `backup.service` has no `[Install]` `WantedBy`, so it cannot be boot-enabled (SCH-01)
- units: `backup.timer` has `Persistent=false`, the watchdog timer has `Persistent=true`
- **TEST-04**: a run with a good snapshot and archive but a failed upload reports
  `BACKUP:SUCCESS ARCHIVE:SUCCESS CLOUD:FAILED`, the subject names only the cloud, and the body
  never claims the backup is offsite

Real-environment on the test VPS:

- `systemd-analyze verify` on all four new/changed units, and `systemd-analyze calendar` against
  both a valid and an invalid expression through `backupctl`
- a real `backup.timer` installed, `systemctl list-timers` showing the next elapse, then removed
- real `msmtp` present but unconfigured, to exercise the genuine failure and spool path
- a report rendered from the `result.json` of a real full `bin/backup-run`
- full suite green including the 203 existing tests; `shellcheck` clean
- `git diff` confirming `report-generator.sh`, `services/`, `backup-orchestrator.sh`,
  `lib/common.sh` untouched

Not verifiable here: delivery to the real recipient through the real SMTP relay, and therefore
whether the rendered mail looks right in the user's client. That belongs to the server run.

---

*Plan created: 2026-07-26*
*Next: implement tasks 1-13, then run the verification tiers in §7.*

## 9. Execution Outcome (2026-07-26)

**Status: complete.** All 13 tasks implemented. Final verification on the disposable VPS in a single clean pass:

- `bats tests/` — **285/285 pass, exit 0** (Phase 4 closed at 203; Phase 5 adds 82).
- `shellcheck --shell=bash` over every V3 file, module, stub and helper — `CLEAN_NO_WARNINGS`.
- V2 untouched: `git diff` empty for `backup-orchestrator.sh`, `lib/common.sh`, `services/`, `report-generator.sh`.
- Host integrity after the run: `/usr/bin/rsync` genuine (534680 bytes, 3.2.7), 25 containers running, 0 `backup*` units left in `/etc/systemd/system`, all test directories removed.

### Real-environment validation (not stubs)

| Check | Result |
|---|---|
| `systemd-analyze verify` on all 5 units | OK, no warnings (`backup.service`, `backup.timer`, `backup-mail-retry.{service,timer}`, `backup-watchdog.{service,timer}`) |
| Real `systemd-analyze calendar` | accepts `*-*-* 06:30:00`, rejects malformed expressions — `backupctl apply-config` validation is against the real parser, not a regex |
| `backupctl apply-config` | writes the `backup.timer` drop-in on a valid calendar; writes **nothing** on an invalid one |
| Real `backup.timer` installed and started | `systemctl list-timers` reported the next elapse — scheduling works end to end (SCH-02) |
| `systemctl enable backup.service` | **refused**: "The unit files have no installation config". This is the direct proof of SCH-01 — the service can no longer be boot-enabled by accident (closes D-43) |
| Real `msmtp` 1.8.24, unconfigured | `email` module → `WARNING` / `EMAIL_SPOOLED`, exactly 1 entry in the spool. The SMTP failure path was exercised against the real binary's real failure, not a stub exit code |

### Defects found during validation

Two were real code bugs, both in logic that review had passed over:

1. **`severity_suppressed_findings` skipped the most likely acknowledged module.** It iterated the four outcome dimensions, but `smart` carries dimension `none`. SMART is precisely the module the operator will acknowledge on this server (D-98 exists because the destination disks are permanently degraded), so `REPORT_ACKNOWLEDGED_CODES` would have appeared to work while never suppressing the one finding it was designed for. Now walks `.modules | keys[]`.
2. **`run_set_aggregate` had a misleading parameter order** — `(backup, docker, archive, cloud)`, with `docker` wedged between the artifact dimensions. It caused a silent status swap while writing a test for this phase. Reordered to `(backup, archive, cloud, docker)`; both call sites in `lib/runner.sh` and the assertions in `tests/state.bats` updated. Nothing shipped with the swap, but the signature was a trap waiting for the next caller.

### Incident: the test helper overwrote the host's `/usr/bin/rsync`

`localflow_path_without()` in `tests/test_helper/localflow.bash` built an isolated `PATH` directory by first symlinking the real binaries into it and then `cp`-ing stubs over the names it wanted to fake. `cp` follows symlinks, so copying the stub onto the `rsync` symlink wrote **through** it and replaced the real `/usr/bin/rsync` on the VPS with a 40-line shell stub.

Detected by a later assertion against real rsync output. Repaired with `apt-get install --reinstall rsync`; verified afterwards as ELF, 534680 bytes, version 3.2.7. Fixed properly by writing stubs first with `cat >` and only symlinking names that have no stub; `localflow_use_real_rsync` was switched from `cp` to `cat >` for the same reason.

Worth recording because the blast radius was a system binary on a host running 25 unrelated containers, and the mechanism — a test helper mutating `/usr/bin` through a symlink it created itself — is invisible in review. Test helpers that construct a `PATH` sandbox must never write into a directory containing symlinks to real binaries.

### Not verified

- **Real SMTP delivery.** The failure/spool path ran against real `msmtp`; a successful send to a real inbox did not, because that needs the production credentials. Whether the message is accepted by the provider, and how the subject renders and truncates in the actual mail client, remain unconfirmed.
- **Rendered report against a real backup.** The body was verified against synthesized `result.json` files covering every severity combination, not against a run over the real disks.
- **Watchdog firing after a genuinely missed schedule.** Tested by driving the script directly with fabricated timestamps; a real missed window on a rebooting host has not occurred yet.
