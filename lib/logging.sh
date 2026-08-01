#!/bin/bash
# =============================================================================
# logging.sh - V3 run/module logging (D-14..D-18)
# =============================================================================
#
# orchestrator.log  -> runner lifecycle events only (module start/finish
#                      status, run start/finish, lock acquired/rejected).
# modules/<name>.log -> full chronological stdout+stderr of that module,
#                      interleaved with structured V3 system-event lines.
#
# System-generated lines carry timestamp, level and enum code:
#   [ISO8601][LEVEL][CODE] message
# External tool output (rsync, tar, rclone, docker, ...) is appended
# unmodified by the runner via redirection into the same module log file.
# =============================================================================

# shellcheck disable=SC2317  # `exit 0` only runs if executed, not sourced
if [ -n "${__BACKUP_LOGGING_LOADED:-}" ]; then
    return 0 2>/dev/null || exit 0
fi
__BACKUP_LOGGING_LOADED=1

BACKUP_LOG_DIR="${BACKUP_LOG_DIR:-/var/log/backup-system}"

# Set by log_init_run; empty until then.
BACKUP_RUN_LOG_DIR=""

# -----------------------------------------------------------------------------
# _iso8601_now
#
# ISO 8601 timestamp with timezone offset, e.g. 2026-07-21T14:00:00-03:00
# -----------------------------------------------------------------------------
_iso8601_now() {
    date +"%Y-%m-%dT%H:%M:%S%:z" 2>/dev/null || date +"%Y-%m-%dT%H:%M:%S%z"
}

# -----------------------------------------------------------------------------
# log_init_run RUN_ID
#
# Creates the run's log directory tree and sets BACKUP_RUN_LOG_DIR.
# Idempotent: safe to call again for the same run.
# -----------------------------------------------------------------------------
log_init_run() {
    local run_id="$1"

    if [ -z "$run_id" ]; then
        echo "log_init_run: run_id is required" >&2
        return 1
    fi

    BACKUP_RUN_LOG_DIR="${BACKUP_LOG_DIR}/runs/${run_id}"
    mkdir -p "${BACKUP_RUN_LOG_DIR}/modules"
    touch "${BACKUP_RUN_LOG_DIR}/orchestrator.log"
}

# -----------------------------------------------------------------------------
# _require_run_log_dir
# -----------------------------------------------------------------------------
_require_run_log_dir() {
    if [ -z "$BACKUP_RUN_LOG_DIR" ]; then
        echo "logging: log_init_run must be called before logging" >&2
        return 1
    fi
    return 0
}

# -----------------------------------------------------------------------------
# log_orchestrator LEVEL CODE MESSAGE
#
# Lifecycle-only line in orchestrator.log. LEVEL: INFO|WARN|ERROR.
# -----------------------------------------------------------------------------
log_orchestrator() {
    local level="$1"
    local code="$2"
    shift 2
    local message="$*"

    _require_run_log_dir || return 1

    printf '[%s][%s][%s] %s\n' "$(_iso8601_now)" "$level" "$code" "$message" \
        >> "${BACKUP_RUN_LOG_DIR}/orchestrator.log"
}

# -----------------------------------------------------------------------------
# module_log_path MODULE
#
# Echoes the absolute path of a module's log file, creating the modules/
# directory if needed. Used by the runner to redirect subprocess output.
# -----------------------------------------------------------------------------
module_log_path() {
    local module="$1"
    _require_run_log_dir || return 1
    printf '%s/modules/%s.log\n' "$BACKUP_RUN_LOG_DIR" "$module"
}

# -----------------------------------------------------------------------------
# log_module MODULE LEVEL CODE MESSAGE
#
# Structured system-event line appended to the module's own log file.
# -----------------------------------------------------------------------------
log_module() {
    local module="$1"
    local level="$2"
    local code="$3"
    shift 3
    local message="$*"
    local log_file

    log_file=$(module_log_path "$module") || return 1
    printf '[%s][%s][%s] %s\n' "$(_iso8601_now)" "$level" "$code" "$message" \
        >> "$log_file"
}

# -----------------------------------------------------------------------------
# log_module_retry_marker MODULE ATTEMPT NEXT_DELAY_SECONDS
#
# Appends a retry marker to the same module log file (D-17). No new file is
# created per attempt.
# -----------------------------------------------------------------------------
log_module_retry_marker() {
    local module="$1"
    local attempt="$2"
    local next_delay="$3"
    local log_file

    log_file=$(module_log_path "$module") || return 1
    printf -- '--- attempt %s (next retry in %ss) ---\n' "$attempt" "$next_delay" \
        >> "$log_file"
}
