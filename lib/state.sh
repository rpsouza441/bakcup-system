#!/bin/bash
# =============================================================================
# state.sh - V3 structured run state (result.json) with atomic writes
# =============================================================================
#
# result.json schema (schema_version: 1) - see 01-PLAN.md section 4.3.
# Every lifecycle transition (RUNNING, retries, completion, failure, skip) is
# persisted atomically via state_write (D-13): write to a per-process temp
# file, then `mv -f` into place on the same filesystem.
#
# Requires: jq (validated by require_cmd in bin/backup-run preflight).
# =============================================================================

# SC2016: jq filters are deliberately single-quoted. The $module/$status/etc.
# inside them are jq variables bound via --arg, not shell variables, and must
# reach jq unexpanded.
# shellcheck disable=SC2016

# SC2317: the `exit 0` is reached only if this library is executed directly
# instead of sourced, which shellcheck cannot infer.
# shellcheck disable=SC2317
if [ -n "${__BACKUP_STATE_LOADED:-}" ]; then
    return 0 2>/dev/null || exit 0
fi
__BACKUP_STATE_LOADED=1

BACKUP_STATE_DIR="${BACKUP_STATE_DIR:-/var/lib/backup-system}"

# Set by state_init_run; used by all other state_* functions and read by
# callers such as bin/backup-run, which is why BACKUP_RUN_ID looks unused
# from inside this file alone.
BACKUP_RUN_DIR=""
BACKUP_RUN_ID=""

# -----------------------------------------------------------------------------
# _iso8601_now (local copy so state.sh has no hard dependency on logging.sh)
# -----------------------------------------------------------------------------
_state_iso8601_now() {
    date +"%Y-%m-%dT%H:%M:%S%:z" 2>/dev/null || date +"%Y-%m-%dT%H:%M:%S%z"
}

# -----------------------------------------------------------------------------
# state_result_file
# -----------------------------------------------------------------------------
state_result_file() {
    printf '%s/result.json\n' "$BACKUP_RUN_DIR"
}

# -----------------------------------------------------------------------------
# cleanup_stale_tmp RUN_DIR
#
# Removes leftover *.tmp.<pid> files from a previous crashed writer. Safe:
# each tmp file is unique per writer PID and only ever renamed by its owner.
# -----------------------------------------------------------------------------
cleanup_stale_tmp() {
    local run_dir="${1:-$BACKUP_RUN_DIR}"
    [ -d "$run_dir" ] || return 0
    find "$run_dir" -maxdepth 1 -name 'result.json.tmp.*' -type f -delete 2>/dev/null
    return 0
}

# -----------------------------------------------------------------------------
# state_write JQ_FILTER [JQ_ARGS...]
#
# Applies JQ_FILTER to the current result.json and atomically replaces it.
# JQ_ARGS are passed through to jq before the filter (e.g. --arg name value).
# -----------------------------------------------------------------------------
state_write() {
    local jq_filter="$1"
    shift
    local target tmp

    target=$(state_result_file)
    tmp="${target}.tmp.$$"

    if ! jq "$@" "$jq_filter" "$target" > "$tmp"; then
        rm -f "$tmp"
        echo "state_write: jq failed applying filter: $jq_filter" >&2
        return 1
    fi

    mv -f "$tmp" "$target"
}

# -----------------------------------------------------------------------------
# generate_run_id
#
# Sortable, filesystem-safe run ID: YYYYMMDDTHHMMSS+/-ZZZZ (no colons).
# -----------------------------------------------------------------------------
generate_run_id() {
    date +"%Y%m%dT%H%M%S%z"
}

# -----------------------------------------------------------------------------
# state_init_run [RUN_ID]
#
# Creates $BACKUP_STATE_DIR/runs/<run-id>/result.json with the initial
# schema, handling collisions by suffixing -N. Sets BACKUP_RUN_DIR and
# BACKUP_RUN_ID for subsequent calls in the SAME shell.
#
# IMPORTANT: call this directly (state_init_run "$id"), never via command
# substitution (run_id=$(state_init_run)) - command substitution forks a
# subshell, so the BACKUP_RUN_DIR/BACKUP_RUN_ID globals it sets would be
# lost the instant the subshell exits. After calling it, read the resulting
# ID from $BACKUP_RUN_ID.
# -----------------------------------------------------------------------------
state_init_run() {
    local run_id="${1:-$(generate_run_id)}"
    local base_run_id="$run_id"
    local suffix=1
    local run_dir

    mkdir -p "${BACKUP_STATE_DIR}/runs"

    run_dir="${BACKUP_STATE_DIR}/runs/${run_id}"
    while [ -e "$run_dir" ]; do
        suffix=$((suffix + 1))
        run_id="${base_run_id}-${suffix}"
        run_dir="${BACKUP_STATE_DIR}/runs/${run_id}"
    done

    mkdir -p "$run_dir"
    BACKUP_RUN_DIR="$run_dir"
    # shellcheck disable=SC2034  # read by bin/backup-run after this returns
    BACKUP_RUN_ID="$run_id"

    cleanup_stale_tmp "$run_dir"

    jq -n \
        --arg run_id "$run_id" \
        --arg pid "$$" \
        --arg started_at "$(_state_iso8601_now)" \
        '{
            schema_version: 1,
            run_id: $run_id,
            pid: ($pid | tonumber),
            status: "RUNNING",
            started_at: $started_at,
            finished_at: null,
            modules: {},
            aggregate: {
                backup_status: null,
                archive_status: null,
                cloud_status: null,
                docker_status: null
            }
        }' > "${run_dir}/result.json"

    ln -sfn "$run_dir" "${BACKUP_STATE_DIR}/latest"
}

# -----------------------------------------------------------------------------
# module_register MODULE
#
# Adds a PENDING entry for MODULE if it does not already exist.
# -----------------------------------------------------------------------------
module_register() {
    local module="$1"
    local log_file="modules/${module}.log"

    state_write '
        .modules[$module] //= {
            name: $module,
            status: "PENDING",
            started_at: null,
            finished_at: null,
            duration_seconds: null,
            exit_code: null,
            reason_code: null,
            issues: [],
            summary: null,
            log_file: $log_file,
            artifacts: [],
            metrics: {},
            attempt: 1
        }
    ' --arg module "$module" --arg log_file "$log_file"
}

# -----------------------------------------------------------------------------
# module_set_running MODULE
# -----------------------------------------------------------------------------
module_set_running() {
    local module="$1"

    state_write '
        .modules[$module].status = "RUNNING"
        | .modules[$module].started_at = $started_at
    ' --arg module "$module" --arg started_at "$(_state_iso8601_now)"
}

# -----------------------------------------------------------------------------
# module_bump_attempt MODULE
#
# Increments the attempt counter ahead of a retry (D-17).
# -----------------------------------------------------------------------------
module_bump_attempt() {
    local module="$1"
    state_write '.modules[$module].attempt += 1' --arg module "$module"
}

# -----------------------------------------------------------------------------
# module_set_result MODULE STATUS EXIT_CODE REASON_CODE SUMMARY [ISSUES_JSON]
#
# STATUS must be one of SUCCESS|WARNING|FAILED|SKIPPED.
# ISSUES_JSON, if given, must be a valid JSON array literal (e.g. '[]' or
# '[{"code":"X","context":"y"}]'); defaults to '[]'.
# -----------------------------------------------------------------------------
module_set_result() {
    local module="$1"
    local status="$2"
    local exit_code="$3"
    local reason_code="$4"
    local summary="$5"
    local issues_json="${6:-[]}"
    local finished_at started_at duration_seconds duration_arg

    finished_at="$(_state_iso8601_now)"
    started_at=$(state_get ".modules[\"${module}\"].started_at")

    # Compute duration in Bash rather than jq: jq's fromdateiso8601 only
    # accepts the UTC "...Z" form, not the "+HH:MM"/"-HH:MM" offsets our
    # timestamps use (D-18/PLANO_BACKUP_V3.md require offset-aware ISO 8601).
    # GNU date (Linux/WSL target) parses offset timestamps natively via -d.
    duration_seconds=""
    if [ "$started_at" != "null" ] && [ -n "$started_at" ]; then
        local started_epoch finished_epoch
        started_epoch=$(date -d "$started_at" +%s 2>/dev/null || echo "")
        finished_epoch=$(date -d "$finished_at" +%s 2>/dev/null || echo "")
        if [ -n "$started_epoch" ] && [ -n "$finished_epoch" ]; then
            duration_seconds=$((finished_epoch - started_epoch))
        fi
    fi

    if [ -n "$duration_seconds" ]; then
        duration_arg="$duration_seconds"
    else
        duration_arg="null"
    fi

    state_write '
        .modules[$module].status = $status
        | .modules[$module].finished_at = $finished_at
        | .modules[$module].exit_code = ($exit_code | if . == "" then null else tonumber end)
        | .modules[$module].reason_code = (if $reason_code == "" then null else $reason_code end)
        | .modules[$module].summary = (if $summary == "" then null else $summary end)
        | .modules[$module].issues = $issues
        | .modules[$module].duration_seconds = $duration
    ' \
        --arg module "$module" \
        --arg status "$status" \
        --arg exit_code "$exit_code" \
        --arg reason_code "$reason_code" \
        --arg summary "$summary" \
        --arg finished_at "$finished_at" \
        --argjson issues "$issues_json" \
        --argjson duration "$duration_arg"
}

# -----------------------------------------------------------------------------
# module_set_skipped MODULE REASON_CODE CONTEXT
#
# Convenience wrapper implementing D-02: dependency-failed skip with a
# machine-readable reason and issue context.
# -----------------------------------------------------------------------------
module_set_skipped() {
    local module="$1"
    local reason_code="$2"
    local context="$3"
    local issues_json

    issues_json=$(jq -nc --arg code "$reason_code" --arg context "$context" \
        '[{code: $code, context: $context}]')

    module_set_result "$module" "SKIPPED" "" "$reason_code" \
        "Skipped: $context" "$issues_json"
}

# -----------------------------------------------------------------------------
# module_set_metrics MODULE METRICS_JSON
#
# Stores a module's own measurements (rsync statistics, sizes, hashes) as a
# JSON object. Kept separate from status/reason so the report can present real
# figures without parsing prose, which is what D-12 asks for.
# -----------------------------------------------------------------------------
module_set_metrics() {
    local module="$1"
    local metrics_json="$2"

    state_write '.modules[$module].metrics = $metrics' \
        --arg module "$module" --argjson metrics "$metrics_json"
}

# -----------------------------------------------------------------------------
# module_set_artifacts MODULE ARTIFACTS_JSON
#
# Records the files a module produced, such as the archive and its manifest.
# The schema has carried artifacts[] since Phase 1; Phase 4's archive module is
# the first thing that actually produces named artifacts worth reporting.
# -----------------------------------------------------------------------------
module_set_artifacts() {
    local module="$1"
    local artifacts_json="$2"

    state_write '.modules[$module].artifacts = $artifacts' \
        --arg module "$module" --argjson artifacts "$artifacts_json"
}

# -----------------------------------------------------------------------------
# run_set_status STATUS
# -----------------------------------------------------------------------------
run_set_status() {
    local status="$1"
    state_write '.status = $status' --arg status "$status"
}

# -----------------------------------------------------------------------------
# run_set_aggregate BACKUP_STATUS ARCHIVE_STATUS CLOUD_STATUS DOCKER_STATUS
#
# The reported outcome dimensions. D-06 established backup and docker; Phase 4
# added archive and cloud, because a valid local archive whose upload failed
# must not be presentable as either a clean success or a failed backup.
#
# The argument order matches the order the dimensions are listed everywhere else
# in the project. An earlier version kept docker second for backward
# compatibility, which read as a harmless convenience until it silently swapped
# two statuses in a test; a confusing signature is a latent bug, so it was
# changed and every call site updated.
# -----------------------------------------------------------------------------
run_set_aggregate() {
    local backup_status="$1"
    local archive_status="${2:-}"
    local cloud_status="${3:-}"
    local docker_status="${4:-}"

    state_write '
        .aggregate.backup_status = (if $backup_status == "" then null else $backup_status end)
        | .aggregate.docker_status = (if $docker_status == "" then null else $docker_status end)
        | .aggregate.archive_status = (if $archive_status == "" then null else $archive_status end)
        | .aggregate.cloud_status = (if $cloud_status == "" then null else $cloud_status end)
    ' --arg backup_status "$backup_status" --arg docker_status "$docker_status" \
      --arg archive_status "$archive_status" --arg cloud_status "$cloud_status"
}

# -----------------------------------------------------------------------------
# run_finish STATUS
#
# Sets final run status and finished_at timestamp.
# -----------------------------------------------------------------------------
run_finish() {
    local status="$1"
    state_write '
        .status = $status
        | .finished_at = $finished_at
    ' --arg status "$status" --arg finished_at "$(_state_iso8601_now)"
}

# -----------------------------------------------------------------------------
# state_get JQ_QUERY
#
# Read helper: applies JQ_QUERY (raw output) against the current result.json.
# Primarily used by tests and by report/email in later phases.
# -----------------------------------------------------------------------------
state_get() {
    local jq_query="$1"
    jq -r "$jq_query" "$(state_result_file)"
}
