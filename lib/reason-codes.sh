#!/bin/bash
# =============================================================================
# reason-codes.sh - Central reason-code catalog and validation (V3)
# =============================================================================
#
# Reason codes are module-prefixed, enum-like strings (D-09) drawn from this
# catalog (D-10). Unknown/unregistered codes fall back to
# "<MODULE>_UNKNOWN_ERROR" instead of entering state as arbitrary free text.
#
# This file only owns generic/runner-level and Phase 1 test/fixture codes.
# Real module codes (RSYNC_EXIT_NONZERO, DOCKER_START_TIMEOUT, ...) are added
# to the catalog when those modules are ported in their respective phases.
# =============================================================================

# Guard against double-sourcing.
# shellcheck disable=SC2317  # `exit 0` only runs if executed, not sourced
if [ -n "${__BACKUP_REASON_CODES_LOADED:-}" ]; then
    return 0 2>/dev/null || exit 0
fi
__BACKUP_REASON_CODES_LOADED=1

# -----------------------------------------------------------------------------
# Catalog
# -----------------------------------------------------------------------------
# Associative array: code -> human description.
# Bash 4+ required (present on any modern Debian/Ubuntu and WSL).
declare -gA BACKUP_REASON_CATALOG=(
    # Runner / dependency lifecycle (generic, used by every module)
    ["DEPENDENCY_FAILED"]="A required dependency did not reach SUCCESS/WARNING"
    ["RUN_LOCK_HELD"]="Another run already holds the flock lock"
    ["MODULE_SCRIPT_NOT_FOUND"]="Registered module script is missing or not executable"
    ["MODULE_TIMEOUT"]="Module exceeded its allotted execution time"
    ["MODULE_SIGNALED"]="Module process was terminated by a signal"
    ["FINALIZER_INTERRUPTED"]="Finalizer stage triggered by trap due to interruption"

    # Fixture/fake modules used by Phase 1 self-test and bats suite
    ["FAKE_EXIT_NONZERO"]="Fixture module exited with a non-zero status (expected in tests)"
    ["FAKE_WARNING_CONDITION"]="Fixture module reported a warning condition (expected in tests)"

    # ---------------------------------------------------------------------
    # Docker capture / stop / recovery (Phase 2)
    # ---------------------------------------------------------------------
    ["DOCKER_DAEMON_UNAVAILABLE"]="Docker daemon could not be reached; treated as nothing running"
    ["DOCKER_NO_CONTAINERS_RUNNING"]="No containers were running, so nothing was stopped"
    ["DOCKER_CAPTURE_FAILED"]="Could not capture the list of running containers"
    ["DOCKER_STOP_ESCALATED_TO_KILL"]="One or more containers ignored stop and had to be killed"
    ["DOCKER_STOP_STILL_RUNNING"]="One or more containers were still running after kill, during the snapshot"
    ["DOCKER_CONTAINER_MISSING"]="A captured container no longer exists"
    ["DOCKER_START_FAILED"]="docker start returned a non-zero status for a container"
    ["DOCKER_CONTAINER_EXITED_AFTER_START"]="Container started but was not running once settled"
    ["DOCKER_RESTORE_INCOMPLETE"]="At least one captured container could not be restored"
    ["DOCKER_NO_PENDING_STATE"]="No pending capture state; recovery was a no-op"
    ["DOCKER_STATE_UNREADABLE"]="Capture state file exists but could not be parsed"

    # ---------------------------------------------------------------------
    # Preflight (Phase 3)
    # ---------------------------------------------------------------------
    ["PREFLIGHT_COMMAND_MISSING"]="A required command is not available"
    ["PREFLIGHT_OPTIONAL_COMMAND_MISSING"]="An optional command is not available"
    ["PREFLIGHT_CONFIG_MISSING"]="No configuration file could be found"
    ["PREFLIGHT_CONFIG_UNREADABLE"]="Configuration file exists but could not be loaded"
    ["PREFLIGHT_CONFIG_INCOMPLETE"]="Configuration is missing a required key"
    ["PREFLIGHT_STORAGE_CONFIG_INVALID"]="STORAGES contains an unsafe or malformed entry"
    ["PREFLIGHT_PATH_INVALID"]="A configured path is not an absolute safe path"
    ["PREFLIGHT_PATH_MISSING"]="A required path does not exist or is not readable"
    ["PREFLIGHT_DEST_NOT_MOUNTED"]="Backup destination is not on mounted storage"
    ["PREFLIGHT_CLOCK_UNSYNCED"]="System clock is not synchronised after waiting"
    ["PREFLIGHT_CLOCK_IMPLAUSIBLE"]="System date is outside the plausible range"

    # ---------------------------------------------------------------------
    # Storage mounting (Phase 3)
    # ---------------------------------------------------------------------
    ["STORAGE_UUID_NOT_FOUND"]="Disk UUID did not appear within the retry window"
    ["STORAGE_ENTRY_INVALID"]="A STORAGES entry is malformed or unsafe"
    ["STORAGE_UUID_DUPLICATE"]="The same UUID appears more than once in STORAGES"
    ["STORAGE_MOUNT_DUPLICATE"]="The same mountpoint appears more than once in STORAGES"
    ["STORAGE_CONFIG_INVALID"]="Storage refused to mutate disks because its configuration is invalid"
    ["STORAGE_COMMAND_MISSING"]="A command required for safe storage handling is unavailable"
    ["STORAGE_DEVICE_ALREADY_MOUNTED"]="Resolved device is already mounted at another path"
    ["STORAGE_FSCK_REPAIRED"]="fsck corrected filesystem errors"
    ["STORAGE_FSCK_REBOOT_ADVISED"]="fsck corrected errors and advises a reboot"
    ["STORAGE_FSCK_UNCORRECTED"]="fsck left uncorrected errors: the disk is failing"
    ["STORAGE_FSCK_FAILED"]="fsck could not run or failed operationally"
    ["STORAGE_MOUNT_FAILED"]="Filesystem could not be mounted"
    ["STORAGE_DEST_UNAVAILABLE"]="The storage holding the backup destination is unavailable"
    ["STORAGE_VERIFY_FAILED"]="Mount point did not verify after mounting"
    ["STORAGE_NONE_CONFIGURED"]="No storages are configured"

    # ---------------------------------------------------------------------
    # SMART (Phase 3)
    # ---------------------------------------------------------------------
    ["SMART_TOOL_MISSING"]="smartctl is not installed; SMART data was not collected"
    ["SMART_SCAN_FAILED"]="Device scan produced no usable devices"
    ["SMART_DEVICE_ALERT"]="Device reported one or more SMART alerts"
    ["SMART_HEALTH_NOT_PASSED"]="Device overall health did not report PASSED"

    # ---------------------------------------------------------------------
    # Preventive cleanup (Phase 3)
    # ---------------------------------------------------------------------
    ["CLEANUP_FREED_SPACE"]="Removed old incremental folders to free space"
    ["CLEANUP_REMOVED_DAILY"]="A dated incremental folder was removed"
    ["CLEANUP_STILL_LOW_SPACE"]="Free space is still below the threshold after cleaning"
    ["CLEANUP_NOTHING_REMOVABLE"]="Space is low but nothing may safely be removed"

    # ---------------------------------------------------------------------
    # Rsync snapshot (Phase 3)
    # ---------------------------------------------------------------------
    ["RSYNC_DEST_NOT_MOUNTED"]="Destination is not on mounted storage; refused to write"
    ["RSYNC_SOURCE_MISSING"]="Source path does not exist or is unreadable"
    ["RSYNC_EXCLUDE_MISSING"]="Configured rsync exclude file is missing"
    ["RSYNC_EXIT_NONZERO"]="rsync exited with a failure status"
    ["RSYNC_PARTIAL_TRANSFER"]="Partial transfer: some files were not copied"
    ["RSYNC_SOURCE_VANISHED"]="Some source files vanished during transfer"
    ["RSYNC_MAX_DELETE_REACHED"]="The --max-delete limit stopped deletions"
    ["RSYNC_FILE_ERROR"]="rsync reported an error for a specific file"
    ["RSYNC_ISSUES_TRUNCATED"]="Per-file error list was truncated"
    ["RSYNC_STATS_UNPARSEABLE"]="Could not parse the rsync statistics block"

    # ---------------------------------------------------------------------
    # Archive creation (Phase 4)
    # ---------------------------------------------------------------------
    ["ARCHIVE_SNAPSHOT_MISSING"]="Snapshot directory does not exist; nothing to archive"
    ["ARCHIVE_DEST_NOT_MOUNTED"]="Archive destination is not on mounted storage"
    ["ARCHIVE_SNAPSHOT_EMPTY"]="Snapshot directory is empty; refusing to archive nothing"
    ["ARCHIVE_INSUFFICIENT_SPACE"]="Not enough free space to create the archive"
    ["ARCHIVE_TAR_FAILED"]="tar failed while creating the archive"
    ["ARCHIVE_CORRUPT"]="Archive failed its integrity listing after creation"
    ["ARCHIVE_HASH_FAILED"]="Could not compute the archive checksum"
    ["ARCHIVE_MANIFEST_FAILED"]="Could not write the archive manifest"

    # ---------------------------------------------------------------------
    # Provider-neutral rclone upload and verification (Phase 4)
    # ---------------------------------------------------------------------
    ["CLOUD_RCLONE_MISSING"]="rclone is not installed"
    ["CLOUD_REMOTE_NOT_CONFIGURED"]="No rclone remote was configured"
    ["CLOUD_NO_ARCHIVE"]="No archive was produced, so there is nothing to upload"
    ["CLOUD_REMOTE_UNREACHABLE"]="The rclone remote did not respond"
    ["CLOUD_UPLOAD_FAILED"]="rclone reported a failed upload"
    ["CLOUD_UPLOAD_TIMEOUT"]="Upload exceeded the configured ceiling"
    ["CLOUD_REMOTE_MISSING"]="Uploaded object could not be found on the remote"
    ["CLOUD_SIZE_MISMATCH"]="Remote size does not match the local archive"
    ["CLOUD_VERIFY_FAILED"]="Remote verification failed; object left unpromoted"
    ["CLOUD_PROMOTE_FAILED"]="Verified object could not be renamed to its final name"
    ["CLOUD_MANIFEST_UPLOAD_FAILED"]="Archive was promoted but its manifest did not upload"

    # Legacy aliases let historical result.json files remain renderable.
    ["ONEDRIVE_RCLONE_MISSING"]="rclone is not installed"
    ["ONEDRIVE_NO_ARCHIVE"]="No archive was produced, so there is nothing to upload"
    ["ONEDRIVE_REMOTE_UNREACHABLE"]="The rclone remote did not respond"
    ["ONEDRIVE_UPLOAD_FAILED"]="rclone reported a failed upload"
    ["ONEDRIVE_UPLOAD_TIMEOUT"]="Upload exceeded the configured ceiling"
    ["ONEDRIVE_REMOTE_MISSING"]="Uploaded object could not be found on the remote"
    ["ONEDRIVE_SIZE_MISMATCH"]="Remote size does not match the local archive"
    ["ONEDRIVE_VERIFY_FAILED"]="Remote verification failed; object left unpromoted"
    ["ONEDRIVE_PROMOTE_FAILED"]="Verified object could not be renamed to its final name"
    ["ONEDRIVE_MANIFEST_UPLOAD_FAILED"]="Archive was promoted but its manifest did not upload"

    # ---------------------------------------------------------------------
    # Retention (Phase 4)
    # ---------------------------------------------------------------------
    ["RETENTION_LOCAL_REMOVED"]="A local artifact was removed"
    ["RETENTION_REMOTE_REMOVED"]="A remote artifact was removed"
    ["RETENTION_PARTIAL_REMOVED"]="A stale partial upload was removed"
    ["RETENTION_KEPT_LAST_VALID"]="Kept the most recent backup regardless of its age"
    ["RETENTION_REMOTE_UNAVAILABLE"]="Remote pruning was skipped; the remote was unreachable"
    ["RETENTION_REMOVAL_FAILED"]="An artifact could not be removed"

    # ---------------------------------------------------------------------
    # Report rendering and severity (Phase 5)
    # ---------------------------------------------------------------------
    ["REPORT_STATE_MISSING"]="No result.json to render a report from"
    ["REPORT_RENDER_FAILED"]="The report could not be rendered"
    ["REPORT_SEVERITY_DOWNGRADED"]="Severity was reduced by acknowledged reason codes"

    # ---------------------------------------------------------------------
    # Email delivery (Phase 5)
    # ---------------------------------------------------------------------
    ["EMAIL_SENT"]="Report delivered by email"
    ["EMAIL_SPOOLED"]="Delivery failed; the report was spooled for retry"
    ["EMAIL_MSMTP_MISSING"]="msmtp is not installed"
    ["EMAIL_NO_RECIPIENT"]="No recipient is configured"
    ["EMAIL_SPOOL_WRITE_FAILED"]="Delivery failed and the report could not be spooled"
    ["EMAIL_SPOOL_EXPIRED"]="A spooled report was discarded for being too old"

    # ---------------------------------------------------------------------
    # Watchdog (Phase 5)
    # ---------------------------------------------------------------------
    ["WATCHDOG_NO_RECENT_RUN"]="No backup run within the expected window"
    ["WATCHDOG_RUN_STALE"]="A run has been RUNNING for longer than allowed"
    ["WATCHDOG_DOCKER_STATE_PENDING"]="A Docker capture is pending; containers may be stopped"

    # ---------------------------------------------------------------------
    # Scheduling (Phase 5)
    # ---------------------------------------------------------------------
    ["SCHEDULE_INVALID_CALENDAR"]="The configured OnCalendar expression does not parse"
    ["SCHEDULE_APPLIED"]="The schedule drop-in was written and the timer reloaded"
)

# -----------------------------------------------------------------------------
# validate_reason_code MODULE CODE
#
# Returns (echoes) CODE if present in the catalog, otherwise echoes
# "<MODULE>_UNKNOWN_ERROR" (uppercased module name) and returns 1 so callers
# can detect and log the fallback (D-10).
# -----------------------------------------------------------------------------
validate_reason_code() {
    local module="$1"
    local code="$2"
    local module_upper

    if [ -z "$code" ]; then
        return 0
    fi

    if [ -n "${BACKUP_REASON_CATALOG[$code]+x}" ]; then
        printf '%s\n' "$code"
        return 0
    fi

    module_upper=$(printf '%s' "$module" | tr '[:lower:]-' '[:upper:]_')
    printf '%s_UNKNOWN_ERROR\n' "$module_upper"
    return 1
}

# -----------------------------------------------------------------------------
# reason_code_description CODE
#
# Echoes the catalog description for CODE, or a generic message if absent.
# -----------------------------------------------------------------------------
reason_code_description() {
    local code="$1"
    printf '%s\n' "${BACKUP_REASON_CATALOG[$code]:-No description registered for this code.}"
}

# -----------------------------------------------------------------------------
# register_reason_code CODE DESCRIPTION
#
# Allows later phases/modules to extend the catalog at load time without
# editing this file, keeping the catalog centrally validated but extensible.
# -----------------------------------------------------------------------------
register_reason_code() {
    local code="$1"
    local description="$2"
    BACKUP_REASON_CATALOG["$code"]="$description"
}
