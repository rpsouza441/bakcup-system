#!/usr/bin/env bats
# =============================================================================
# logging.bats - lib/logging.sh: orchestrator log vs per-module log contract
# =============================================================================

load 'test_helper/common'

setup() {
    backup_test_setup
    load_backup_libs
}

teardown() {
    backup_test_teardown
}

@test "log_init_run creates orchestrator.log and modules/ directory" {
    log_init_run "20260721T140000+0000"

    [ -f "${BACKUP_RUN_LOG_DIR}/orchestrator.log" ]
    [ -d "${BACKUP_RUN_LOG_DIR}/modules" ]
}

@test "log_orchestrator writes lifecycle-only lines with timestamp, level and code" {
    log_init_run "20260721T140000+0000"
    log_orchestrator INFO MODULE_START "Starting module: demo"

    line=$(tail -1 "${BACKUP_RUN_LOG_DIR}/orchestrator.log")

    [[ "$line" == *"[INFO]"* ]]
    [[ "$line" == *"[MODULE_START]"* ]]
    [[ "$line" == *"Starting module: demo"* ]]
    [[ "$line" =~ ^\[[0-9]{4}-[0-9]{2}-[0-9]{2}T ]]
}

@test "log_module writes structured events into the module's own log file" {
    log_init_run "20260721T140000+0000"
    log_module "demo" INFO MODULE_START "Executing demo.sh"

    log_file=$(module_log_path "demo")
    [ -f "$log_file" ]

    line=$(tail -1 "$log_file")
    [[ "$line" == *"[MODULE_START]"* ]]
    [[ "$line" == *"Executing demo.sh"* ]]
}

@test "raw subprocess output can be appended into the same module log without modification" {
    log_init_run "20260721T140000+0000"
    log_module "demo" INFO MODULE_START "Executing demo.sh"

    log_file=$(module_log_path "demo")
    echo "raw tool output line, unmodified" >> "$log_file"

    grep -qF "raw tool output line, unmodified" "$log_file"
    line_count=$(wc -l < "$log_file")
    [ "$line_count" -eq 2 ]
}

@test "log_module_retry_marker appends to the same file rather than creating a new one" {
    log_init_run "20260721T140000+0000"
    log_module "demo" INFO MODULE_START "Executing demo.sh"
    log_module_retry_marker "demo" 2 5

    log_file=$(module_log_path "demo")
    marker_line=$(tail -1 "$log_file")

    [[ "$marker_line" == *"attempt 2"* ]]
    [[ "$marker_line" == *"next retry in 5s"* ]]

    module_files=$(find "${BACKUP_RUN_LOG_DIR}/modules" -type f | wc -l)
    [ "$module_files" -eq 1 ]
}

@test "module_log_path fails cleanly when log_init_run was not called" {
    BACKUP_RUN_LOG_DIR=""
    run module_log_path "demo"
    [ "$status" -ne 0 ]
}
