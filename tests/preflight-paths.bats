#!/usr/bin/env bats
# Post-storage guard against writing snapshots into the root filesystem.

load 'test_helper/common'
load 'test_helper/localflow'

setup() {
    backup_test_setup
    localflow_test_setup
    load_backup_libs
    state_init_run "preflight-paths-test"
    log_init_run "preflight-paths-test"
    stub_free_space_gb 500
}

teardown() {
    backup_test_teardown
}

@test "destination still on root fails after storage" {
    export STUB_DF_MOUNT="/"

    run_module preflight-paths

    [ "$(module_status preflight-paths)" = "FAILED" ]
    [ "$(module_reason preflight-paths)" = "PREFLIGHT_DEST_NOT_MOUNTED" ]
}

@test "destination on a mounted filesystem succeeds" {
    export STUB_DF_MOUNT="${TEST_TMP_DIR}/storage2"

    run_module preflight-paths

    [ "$(module_status preflight-paths)" = "SUCCESS" ]
}

@test "relative DATA_DEST is rejected" {
    printf 'DATA_SOURCE="%s"\nDATA_DEST="relative/path"\nSTORAGES=()\n' \
        "$DATA_SOURCE" > "$BACKUP_CONFIG"

    run_module preflight-paths

    [ "$(module_status preflight-paths)" = "FAILED" ]
    [ "$(module_reason preflight-paths)" = "PREFLIGHT_PATH_INVALID" ]
}
