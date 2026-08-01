#!/bin/bash
# =============================================================================
# config.sh - V3 configuration loader (Phase 3)
# =============================================================================
#
# Resolution order (D-70):
#   1. $BACKUP_CONFIG                       explicit override, used by tests
#   2. /etc/backup-system/backup.conf       runtime config, outside release dirs
#                                           so a rollback never replaces it
#   3. <repo>/config/backup.conf            development fallback
#
# Unlike lib/common.sh, this never calls `exit` when configuration is missing
# (D-71). A module is forbidden from terminating the run, so the loader returns
# a status and `modules/preflight.sh` is what turns a missing or incomplete
# config into a structured failure.
# =============================================================================

# shellcheck disable=SC2317  # `exit 0` only runs if executed, not sourced
if [ -n "${__BACKUP_CONFIG_LOADED:-}" ]; then
    return 0 2>/dev/null || exit 0
fi
__BACKUP_CONFIG_LOADED=1

# Absolute path of the file that was actually loaded, empty if none.
# Read by callers such as preflight, which reports which file was used.
BACKUP_CONFIG_FILE=""
REPORT_CONFIG_FILE=""

# Keys the V3 modules genuinely read. Listing only these means an incomplete
# config produces a precise complaint instead of a vague failure much later.
BACKUP_CONFIG_REQUIRED_KEYS="DATA_SOURCE DATA_DEST"

# -----------------------------------------------------------------------------
# config_candidate_paths
# -----------------------------------------------------------------------------
config_candidate_paths() {
    local repo_root="${1:-}"

    # An explicit override is authoritative. Falling through to /etc when the
    # requested file is absent can make a test or recovery command silently
    # consume the host's production configuration instead.
    if [ -n "${BACKUP_CONFIG:-}" ]; then
        printf '%s\n' "$BACKUP_CONFIG"
        return 0
    fi
    printf '%s\n' "/etc/backup-system/backup.conf"
    [ -n "$repo_root" ] && printf '%s\n' "${repo_root}/config/backup.conf"
    return 0
}

# -----------------------------------------------------------------------------
# config_load [REPO_ROOT]
#
# Sources the first candidate that exists and sets BACKUP_CONFIG_FILE.
# Returns 1 when no candidate exists, 2 when the file exists but could not be
# sourced. Never exits.
# -----------------------------------------------------------------------------
config_load() {
    local repo_root="${1:-}"
    local candidate

    while IFS= read -r candidate; do
        [ -n "$candidate" ] || continue
        [ -f "$candidate" ] || continue

        # shellcheck disable=SC1090
        if source "$candidate"; then
            # shellcheck disable=SC2034  # read by callers after this returns
            BACKUP_CONFIG_FILE="$candidate"

            # Reporting settings live beside backup.conf. REPORT_CONFIG is an
            # explicit override for tests and recovery commands; otherwise
            # load the companion report.conf from the selected config folder.
            local report_candidate="${REPORT_CONFIG:-$(dirname "$candidate")/report.conf}"
            if [ -f "$report_candidate" ]; then
                # shellcheck disable=SC1090
                if ! source "$report_candidate"; then
                    echo "config_load: failed to source $report_candidate" >&2
                    return 2
                fi
                # shellcheck disable=SC2034  # exposed to operators/preflight diagnostics
                REPORT_CONFIG_FILE="$report_candidate"
            elif [ -n "${REPORT_CONFIG:-}" ]; then
                echo "config_load: explicit report config not found: $report_candidate" >&2
                return 2
            fi
            return 0
        fi

        echo "config_load: failed to source $candidate" >&2
        return 2
    done < <(config_candidate_paths "$repo_root")

    return 1
}

# -----------------------------------------------------------------------------
# config_missing_keys
#
# Echoes the names of required keys that are unset or empty, one per line.
# -----------------------------------------------------------------------------
config_missing_keys() {
    local key
    for key in $BACKUP_CONFIG_REQUIRED_KEYS; do
        if [ -z "${!key:-}" ]; then
            printf '%s\n' "$key"
        fi
    done
    return 0
}

# -----------------------------------------------------------------------------
# config_apply_defaults
#
# Fills in the Phase 3 tunables that have safe defaults, so a config written
# for V2 still works. Values already set are left untouched.
# -----------------------------------------------------------------------------
config_apply_defaults() {
    # --- Rclone mounts -------------------------------------------------------
    # Each entry is NAME|REMOTE_PATH|LOCAL_PATH|MODE. The full remote path is
    # supplied by the operator, so mounts are independent of the backend used
    # by rclone. An empty array means V3 owns no active mount instances.
    if ! declare -p RCLONE_MOUNTS >/dev/null 2>&1; then
        RCLONE_MOUNTS=()
    fi

    # --- Archive (Phase 4) ---------------------------------------------------
    # Where the TAR is written. Defaults to the backup destination to preserve
    # V2 behaviour, but is configurable so the compressed copy can be moved off
    # the destination disk without a code change (D-80). Note it competes with
    # the snapshot for the space MIN_FREE_GB guards.
    ARCHIVE_DIR="${ARCHIVE_DIR:-${DATA_DEST:-}}"
    ARCHIVE_FORMAT="${ARCHIVE_FORMAT:-tar.gz}"

    # --- Rclone remote (Phase 4) ---------------------------------------------
    # Credentials and provider selection belong to `rclone config`, outside
    # this repository. V3 only consumes a configured remote. The ONEDRIVE_*
    # fallbacks keep existing installations working during cutover.
    RCLONE_REMOTE="${RCLONE_REMOTE:-${ONEDRIVE_REMOTE:-}}"
    RCLONE_PATH="${RCLONE_PATH:-${ONEDRIVE_PATH:-SERVER-BACKUP}}"
    RCLONE_PARTIAL_DIR="${RCLONE_PARTIAL_DIR:-${ONEDRIVE_PARTIAL_DIR:-.partial}}"
    RCLONE_CONFIG_FILE="${RCLONE_CONFIG_FILE:-/root/.config/rclone/rclone.conf}"

    # Outer bound on the upload. V2 used `timeout 300` on a `cp` into the VFS
    # mount, which cannot finish a multi-gigabyte transfer and is the likely
    # cause of the reported tar.gz timeout. This ceiling exists only so a stuck
    # transfer cannot run forever; stalls are detected by rclone's own options.
    # It must stay below the unit's TimeoutStartSec or systemd kills the run
    # first. Revisit once a real upload duration has been observed.
    UPLOAD_MAX_SECONDS="${UPLOAD_MAX_SECONDS:-14400}"

    # Opt-in full `rclone check`, which re-reads the whole archive locally.
    # Off by default: rclone already verifies the backend checksum at the end of
    # every transfer, so this would mean another multi-gigabyte read on the
    # degraded destination disk to confirm something already confirmed (D-87).
    RCLONE_DEEP_VERIFY="${RCLONE_DEEP_VERIFY:-${ONEDRIVE_DEEP_VERIFY:-0}}"

    # --- Retention (Phase 4) -------------------------------------------------
    # Split deliberately: local space is the scarce resource and stays at the
    # value in practical use, while the remote uses the stated ideal (D-92).
    TAR_RETENTION_DAYS_LOCAL="${TAR_RETENTION_DAYS_LOCAL:-${TAR_RETENTION_DAYS:-4}}"
    TAR_RETENTION_DAYS_REMOTE="${TAR_RETENTION_DAYS_REMOTE:-7}"
    PARTIAL_MAX_AGE_HOURS="${PARTIAL_MAX_AGE_HOURS:-24}"
    DAILY_BACKUP_RETENTION="${DAILY_BACKUP_RETENTION:-5}"
    LOG_RETENTION_DAYS="${LOG_RETENTION_DAYS:-30}"

    # --- Reporting and email (Phase 5) ---------------------------------------
    REPORT_DIR="${REPORT_DIR:-${LOG_DIR:-/var/log/backup-system}/reports}"
    REPORT_RETENTION_DAYS="${REPORT_RETENTION_DAYS:-30}"
    EMAIL_FROM="${EMAIL_FROM:-backup@localhost}"

    # Reason codes that must not escalate the email subject (D-98). Known
    # conditions - permanently degraded disks, recurring fsck findings - would
    # otherwise mark every run as failed, and a daily failure email stops being
    # read. These are suppressed ONLY in the subject and severity computation:
    # they always appear in the report body (D-99), because hiding a failing
    # disk is the opposite of this system's purpose.
    #
    # Supersedes V2's SMART_ALERT_LEVEL: SMART_ALERT_LEVEL="INFO" is equivalent
    # to listing SMART_DEVICE_ALERT here.
    REPORT_ACKNOWLEDGED_CODES="${REPORT_ACKNOWLEDGED_CODES:-}"

    SPOOL_DIR="${SPOOL_DIR:-${BACKUP_STATE_DIR:-/var/lib/backup-system}/spool}"
    SPOOL_RETRY_MAX_AGE_HOURS="${SPOOL_RETRY_MAX_AGE_HOURS:-24}"

    # --- Scheduling and watchdog (Phase 5) -----------------------------------
    BACKUP_ON_CALENDAR="${BACKUP_ON_CALENDAR:-*-*-* 06:30:00}"

    # A day plus slack: the watchdog exists because Persistent=false means a
    # host booting after the scheduled hour produces no backup and no email,
    # and silence is indistinguishable from success (D-101).
    WATCHDOG_MAX_AGE_HOURS="${WATCHDOG_MAX_AGE_HOURS:-26}"
    WATCHDOG_STALE_RUN_HOURS="${WATCHDOG_STALE_RUN_HOURS:-8}"

    # --- Controlled power cycle (Phase 6) -----------------------------------
    # Five hours by default: the host can power off after its nightly work and
    # wake for the next cycle. Firmware support for rtcwake mode "off" must be
    # proven progressively before the timer is enabled.
    POWER_CYCLE_WAKE_SECONDS="${POWER_CYCLE_WAKE_SECONDS:-18000}"
    POWER_CYCLE_MIN_SECONDS="${POWER_CYCLE_MIN_SECONDS:-300}"
    POWER_CYCLE_MAX_SECONDS="${POWER_CYCLE_MAX_SECONDS:-86400}"
    RTCWAKE_BIN="${RTCWAKE_BIN:-/usr/sbin/rtcwake}"
    POWER_CYCLE_DOCKER_STATE="${POWER_CYCLE_DOCKER_STATE:-${BACKUP_RUNTIME_DIR:-/run/backup-system}/docker-running.list}"

    # Free-space floor on DATA_DEST. Replaces V2's "1.5x the du of the source"
    # rule (D-62). The default is provisional until the real capacity of the
    # destination disk is known (D-63).
    MIN_FREE_GB="${MIN_FREE_GB:-50}"

    # Dated incremental folders that preventive cleanup must never remove.
    CLEANUP_MIN_KEEP_DAILY="${CLEANUP_MIN_KEEP_DAILY:-2}"

    # Bounded wait for the clock to synchronise before preflight gives up.
    NTP_WAIT_SECONDS="${NTP_WAIT_SECONDS:-120}"

    # Cap on how many per-file rsync errors are recorded individually.
    RSYNC_MAX_ISSUE_FILES="${RSYNC_MAX_ISSUE_FILES:-50}"

    # Retained from V2.
    UUID_CHECK_ATTEMPTS="${UUID_CHECK_ATTEMPTS:-6}"
    UUID_CHECK_INTERVAL="${UUID_CHECK_INTERVAL:-10}"

    return 0
}
