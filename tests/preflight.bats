#!/usr/bin/env bats
# =============================================================================
# preflight.bats - LOCAL-03: commands, config, paths, clock
# =============================================================================

load 'test_helper/common'
load 'test_helper/localflow'

setup() {
    backup_test_setup
    localflow_test_setup
    load_backup_libs
    state_init_run "preflight-test"
    log_init_run "preflight-test"
    stub_free_space_gb 500
}

teardown() {
    backup_test_teardown
}

@test "all checks passing yields SUCCESS" {
    run_module preflight

    [ "$(module_status preflight)" = "SUCCESS" ]
}

@test "a missing required command fails with PREFLIGHT_COMMAND_MISSING" {
    # Run the module directly with a curated PATH that lacks rsync. Overriding
    # PATH around run_module would take jq away from the runner instead.
    reduced=$(localflow_path_without rsync)

    PATH="$reduced" run_module_direct preflight

    [ "$status" -eq 1 ]
    codes=$(direct_issue_codes)
    [[ "$codes" == *"PREFLIGHT_COMMAND_MISSING"* ]]
    contexts=$(direct_issue_contexts)
    [[ "$contexts" == *"rsync"* ]]
}

@test "a missing optional command is only a WARNING" {
    # smartctl is optional; hide just that one by pointing PATH at a copy of the
    # stub dir without it.
    cp -r "$STUB_BIN_DIR" "${TEST_TMP_DIR}/stubs"
    rm -f "${TEST_TMP_DIR}/stubs/smartctl"
    PATH="${TEST_TMP_DIR}/stubs:${PATH}" run_module preflight

    # Still not FAILED: an optional tool must never block the backup.
    [ "$(module_status preflight)" != "FAILED" ]
}

@test "a missing config file fails with PREFLIGHT_CONFIG_MISSING" {
    BACKUP_CONFIG="${TEST_TMP_DIR}/does-not-exist.conf" run_module preflight

    [ "$(module_status preflight)" = "FAILED" ]
    codes=$(module_issue_codes preflight)
    [[ "$codes" == *"PREFLIGHT_CONFIG_MISSING"* ]]
}

@test "a config missing a required key fails with PREFLIGHT_CONFIG_INCOMPLETE" {
    printf 'DATA_SOURCE="%s"\n' "$DATA_SOURCE" > "$BACKUP_CONFIG"
    # The helper exports DATA_DEST for the other tests' convenience; unset it
    # here or the module would inherit it from the environment and see nothing
    # missing.
    unset DATA_DEST

    run_module preflight

    [ "$(module_status preflight)" = "FAILED" ]
    codes=$(module_issue_codes preflight)
    [[ "$codes" == *"PREFLIGHT_CONFIG_INCOMPLETE"* ]]
    contexts=$(module_issue_contexts preflight)
    [[ "$contexts" == *"DATA_DEST"* ]]
}

@test "an unreadable source path fails with PREFLIGHT_PATH_MISSING" {
    printf 'DATA_SOURCE="%s"\nDATA_DEST="%s"\n' \
        "${TEST_TMP_DIR}/no-such-source" "$DATA_DEST" > "$BACKUP_CONFIG"

    run_module preflight

    [ "$(module_status preflight)" = "FAILED" ]
    codes=$(module_issue_codes preflight)
    [[ "$codes" == *"PREFLIGHT_PATH_MISSING"* ]]
}

@test "base preflight does not require DATA_DEST to be mounted yet" {
    # Destination validation belongs after storage. This is the boot-time
    # regression: physical disks are intentionally not in /etc/fstab.
    export STUB_DF_MOUNT="/"

    run_module preflight

    [ "$(module_status preflight)" = "SUCCESS" ]
    ! grep -q '^df ' "$STUB_CALL_LOG"
}

@test "malformed STORAGES fails before any disk command" {
    stub_config_storages "uuid:relative:bad:1"

    run_module preflight

    [ "$(module_status preflight)" = "FAILED" ]
    [ "$(module_reason preflight)" = "PREFLIGHT_STORAGE_CONFIG_INVALID" ]
    codes=$(module_issue_codes preflight)
    [[ "$codes" == *"STORAGE_ENTRY_INVALID"* ]]
    ! grep -Eq '^(blkid|fsck.ext4|mount )' "$STUB_CALL_LOG"
}

@test "duplicate UUID and mountpoint are rejected" {
    stub_config_storages \
        "same-uuid:${TEST_TMP_DIR}/storage:a:1" \
        "same-uuid:${TEST_TMP_DIR}/storage:b:0"

    run_module preflight

    [ "$(module_status preflight)" = "FAILED" ]
    codes=$(module_issue_codes preflight)
    [[ "$codes" == *"STORAGE_UUID_DUPLICATE"* ]]
    [[ "$codes" == *"STORAGE_MOUNT_DUPLICATE"* ]]
}

@test "an unsynchronised clock fails after the bounded wait" {
    export STUB_NTP_SYNCED=no

    run_module preflight

    [ "$(module_status preflight)" = "FAILED" ]
    codes=$(module_issue_codes preflight)
    [[ "$codes" == *"PREFLIGHT_CLOCK_UNSYNCED"* ]]
}

@test "a clock that synchronises during the wait is accepted" {
    # Unsynchronised for the first call, synchronised afterwards.
    export STUB_NTP_SYNCED="after:1"

    run_module preflight

    [ "$(module_status preflight)" = "SUCCESS" ]
}

@test "the NTP wait is bounded and does not hang" {
    export STUB_NTP_SYNCED=no
    export NTP_WAIT_SECONDS=2

    start=$(date +%s)
    run_module preflight
    elapsed=$(( $(date +%s) - start ))

    # Generous ceiling: the point is that it terminates rather than waiting the
    # production default of two minutes.
    [ "$elapsed" -lt 20 ]
}
