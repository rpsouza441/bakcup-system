#!/usr/bin/env bats
# =============================================================================
# state.bats - lib/state.sh: init schema, atomic writes, reason-code fallback
# =============================================================================

load 'test_helper/common'

setup() {
    backup_test_setup
    load_backup_libs
}

teardown() {
    backup_test_teardown
}

@test "state_init_run creates result.json with valid initial schema" {
    state_init_run
    run_id="$BACKUP_RUN_ID"
    [ -n "$run_id" ]

    result_file="${BACKUP_STATE_DIR}/runs/${run_id}/result.json"
    [ -f "$result_file" ]

    schema_version=$(jq -r '.schema_version' "$result_file")
    status=$(jq -r '.status' "$result_file")
    modules=$(jq -r '.modules | length' "$result_file")

    [ "$schema_version" = "1" ]
    [ "$status" = "RUNNING" ]
    [ "$modules" = "0" ]
}

@test "state_init_run creates a 'latest' symlink pointing to the run dir" {
    state_init_run
    run_id="$BACKUP_RUN_ID"
    latest_target=$(readlink -f "${BACKUP_STATE_DIR}/latest")
    run_dir=$(readlink -f "${BACKUP_STATE_DIR}/runs/${run_id}")

    [ "$latest_target" = "$run_dir" ]
}

@test "state_init_run avoids collisions by suffixing -N" {
    fixed_id="20260721T140000+0000"
    state_init_run "$fixed_id"
    run_id_1="$BACKUP_RUN_ID"
    [ "$run_id_1" = "$fixed_id" ]

    state_init_run "$fixed_id"
    run_id_2="$BACKUP_RUN_ID"
    [ "$run_id_2" = "${fixed_id}-2" ]
    [ "$run_id_1" != "$run_id_2" ]
}

@test "module_register adds a PENDING entry with expected fields" {
    state_init_run
    module_register "demo"

    status=$(state_get '.modules["demo"].status')
    log_file=$(state_get '.modules["demo"].log_file')
    attempt=$(state_get '.modules["demo"].attempt')

    [ "$status" = "PENDING" ]
    [ "$log_file" = "modules/demo.log" ]
    [ "$attempt" = "1" ]
}

@test "module_set_running then module_set_result persists atomically and computes duration" {
    state_init_run
    module_register "demo"

    module_set_running "demo"
    started=$(state_get '.modules["demo"].started_at')
    [ "$started" != "null" ]

    sleep 1
    module_set_result "demo" "SUCCESS" "0" "" "All good"

    status=$(state_get '.modules["demo"].status')
    exit_code=$(state_get '.modules["demo"].exit_code')
    summary=$(state_get '.modules["demo"].summary')
    duration=$(state_get '.modules["demo"].duration_seconds')

    [ "$status" = "SUCCESS" ]
    [ "$exit_code" = "0" ]
    [ "$summary" = "All good" ]
    [ "$duration" -ge 0 ]
}

@test "module_set_skipped records DEPENDENCY_FAILED with issue context" {
    state_init_run
    module_register "demo"

    module_set_skipped "demo" "DEPENDENCY_FAILED" "dependency 'x' did not reach SUCCESS/WARNING"

    status=$(state_get '.modules["demo"].status')
    reason=$(state_get '.modules["demo"].reason_code')
    issue_code=$(state_get '.modules["demo"].issues[0].code')

    [ "$status" = "SKIPPED" ]
    [ "$reason" = "DEPENDENCY_FAILED" ]
    [ "$issue_code" = "DEPENDENCY_FAILED" ]
}

@test "validate_reason_code falls back to <MODULE>_UNKNOWN_ERROR for unregistered codes" {
    # `run` (not command substitution) because the fallback path intentionally
    # returns non-zero to signal that a substitution happened (D-10), and the
    # test body runs under `set -e`.
    run validate_reason_code "rsync" "SOME_MADE_UP_CODE"
    [ "$status" -eq 1 ]
    [ "$output" = "RSYNC_UNKNOWN_ERROR" ]
}

@test "validate_reason_code passes through known catalog codes" {
    result=$(validate_reason_code "runner" "DEPENDENCY_FAILED")
    [ "$result" = "DEPENDENCY_FAILED" ]
}

@test "cleanup_stale_tmp removes leftover tmp files without touching result.json" {
    state_init_run
    touch "${BACKUP_RUN_DIR}/result.json.tmp.99999"

    cleanup_stale_tmp "$BACKUP_RUN_DIR"

    [ ! -f "${BACKUP_RUN_DIR}/result.json.tmp.99999" ]
    [ -f "${BACKUP_RUN_DIR}/result.json" ]
}

@test "run_set_aggregate records the four dimensions in order" {
    state_init_run
    # backup, archive, cloud, docker - the same order used everywhere else.
    run_set_aggregate "SUCCESS" "WARNING" "FAILED" "SUCCESS"
    run_finish "FAILED"

    [ "$(state_get '.aggregate.backup_status')" = "SUCCESS" ]
    [ "$(state_get '.aggregate.archive_status')" = "WARNING" ]
    [ "$(state_get '.aggregate.cloud_status')" = "FAILED" ]
    [ "$(state_get '.aggregate.docker_status')" = "SUCCESS" ]
    [ "$(state_get '.status')" = "FAILED" ]
    [ "$(state_get '.finished_at')" != "null" ]
}
