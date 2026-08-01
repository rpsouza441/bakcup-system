#!/bin/bash
# =============================================================================
# email.sh - Render and deliver the report, as a finalizer (REP-01, REP-02)
# =============================================================================
#
# Replaces V2's separate 09:00 report timer. Running as a finalizer means it
# happens for every outcome - success, warning, failure, and runs where modules
# were skipped - which is exactly when the report matters most. It is registered
# after docker-start, so on a signal the containers are restored first and a
# partial report is attempted afterwards (PLANO section 10).
#
# Tagged with dimension "none": whether the mail got out says nothing about
# whether the backup is usable, and letting a mail failure degrade
# backup_status would misreport a perfectly good backup. A failed delivery is
# covered by the spool and the watchdog instead.
#
# Exit codes: 0 = SUCCESS, 2 = WARNING (spooled), 1 = FAILED (nothing rendered).
# =============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/config.sh"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/severity.sh"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/report.sh"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/notify.sh"

config_load "$SCRIPT_DIR" || true
config_apply_defaults

# config_apply_defaults runs after the config file is sourced, so re-read the
# values the libraries captured at source time.
SPOOL_DIR="${SPOOL_DIR:-/var/lib/backup-system/spool}"
SPOOL_RETRY_MAX_AGE_HOURS="${SPOOL_RETRY_MAX_AGE_HOURS:-24}"
REPORT_ACKNOWLEDGED_CODES="${REPORT_ACKNOWLEDGED_CODES:-}"

emit() { # emit <reason> <summary>
    if [ -n "$1" ] && [ -n "${MODULE_REASON_FILE:-}" ]; then
        printf '%s\n' "$1" > "$MODULE_REASON_FILE"
    fi
    if [ -n "${MODULE_SUMMARY_FILE:-}" ]; then
        printf '%s\n' "$2" > "$MODULE_SUMMARY_FILE"
    fi
}

RESULT_FILE="${BACKUP_RUN_DIR:-}/result.json"

if [ -z "${BACKUP_RUN_DIR:-}" ] || [ ! -f "$RESULT_FILE" ]; then
    echo "No result.json at ${RESULT_FILE:-<unset>}; nothing to report"
    emit REPORT_STATE_MISSING "No run state to build a report from"
    exit 1
fi

# -----------------------------------------------------------------------------
# Render
# -----------------------------------------------------------------------------
REPORT_PATH="${BACKUP_RUN_DIR}/report.txt"

echo "Rendering report from $RESULT_FILE"
if ! report_write "$RESULT_FILE" "$REPORT_PATH"; then
    echo "Report rendering failed"
    emit REPORT_RENDER_FAILED "The report could not be rendered from run state"
    exit 1
fi
echo "Report written to $REPORT_PATH"

# A copy outside the run directory, and a stable path for quick inspection.
if [ -n "${REPORT_DIR:-}" ]; then
    mkdir -p "$REPORT_DIR"
    RUN_ID="${BACKUP_RUN_ID:-$(jq -r '.run_id // "unknown"' "$RESULT_FILE")}"
    cp -f "$REPORT_PATH" "${REPORT_DIR}/backup_report_${RUN_ID}.txt" 2>/dev/null || true
    ln -sfn "${REPORT_DIR}/backup_report_${RUN_ID}.txt" "${REPORT_DIR}/latest.txt" 2>/dev/null || true

    # Prune old reports here rather than in retention: this module owns them.
    find "$REPORT_DIR" -maxdepth 1 -type f -name 'backup_report_*.txt' \
        -mtime "+${REPORT_RETENTION_DAYS:-30}" -delete 2>/dev/null || true
fi

# -----------------------------------------------------------------------------
# Subject
# -----------------------------------------------------------------------------
HOST="$(hostname -s 2>/dev/null || hostname)"
SUBJECT="$(severity_subject "$RESULT_FILE" "$HOST")"
echo "Subject: $SUBJECT"

if severity_was_downgraded "$RESULT_FILE"; then
    echo "Severity was reduced by acknowledged codes; the report lists them:"
    severity_suppressed_findings "$RESULT_FILE" | sed 's/^/  /'
fi

# -----------------------------------------------------------------------------
# Deliver
# -----------------------------------------------------------------------------
if [ -n "${MODULE_METRICS_FILE:-}" ]; then
    jq -n \
        --arg subject "$SUBJECT" \
        --arg report_path "$REPORT_PATH" \
        --arg overall "$(severity_overall "$RESULT_FILE")" \
        --arg downgraded "$(severity_was_downgraded "$RESULT_FILE" && echo yes || echo no)" \
        '{subject: $subject, report_path: $report_path,
          effective_status: $overall, severity_downgraded: $downgraded}' \
        > "$MODULE_METRICS_FILE"
fi

if [ -n "${MODULE_ARTIFACTS_FILE:-}" ]; then
    jq -n --arg p "$REPORT_PATH" '[{kind: "report", path: $p}]' > "$MODULE_ARTIFACTS_FILE"
fi

send_rc=0
notify_send_or_spool "$SUBJECT" "$REPORT_PATH" "${BACKUP_RUN_ID:-run}" || send_rc=$?

case "$send_rc" in
    0)
        emit "" "Report delivered: $SUBJECT"
        echo "email SUCCESS"
        exit 0
        ;;
    1)
        emit EMAIL_SPOOLED \
            "Delivery failed; the report was spooled for retry: $SUBJECT"
        echo "email WARNING: spooled for retry"
        exit 2
        ;;
    *)
        if ! notify_msmtp_present; then
            emit EMAIL_MSMTP_MISSING "msmtp is not installed; the report was not delivered"
        elif [ -z "$(notify_recipient)" ]; then
            emit EMAIL_NO_RECIPIENT "No recipient configured; the report was not delivered"
        else
            emit EMAIL_SPOOL_WRITE_FAILED "Delivery failed and the report could not be spooled"
        fi
        echo "email FAILED: could not deliver or spool"
        exit 1
        ;;
esac
