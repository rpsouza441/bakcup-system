#!/usr/bin/env bats
# =============================================================================
# smart.bats - LOCAL-02: structured per-device SMART results
# =============================================================================

load 'test_helper/common'
load 'test_helper/localflow'

setup() {
    backup_test_setup
    localflow_test_setup
    load_backup_libs
    state_init_run "smart-test"
    log_init_run "smart-test"
}

teardown() {
    backup_test_teardown
}

@test "healthy devices yield SUCCESS" {
    stub_smart_device /dev/sda sat PASSED 0 0 0 38
    stub_smart_device /dev/sdb sat PASSED 0 0 0 40

    run_module smart

    [ "$(module_status smart)" = "SUCCESS" ]
}

@test "a device with pending sectors produces a per-device alert" {
    # Mirrors the real storage1: 200 pending, 200 offline uncorrectable.
    stub_smart_device /dev/sda sat PASSED 0 200 200 42

    run_module smart

    [ "$(module_status smart)" = "WARNING" ]
    [ "$(module_reason smart)" = "SMART_DEVICE_ALERT" ]
    contexts=$(module_issue_contexts smart)
    [[ "$contexts" == *"/dev/sda"* ]]
    [[ "$contexts" == *"pending=200"* ]]
    [[ "$contexts" == *"offline_uncorrectable=200"* ]]
}

@test "only the unhealthy device is reported when others are fine" {
    stub_smart_device /dev/sda sat PASSED 0 0 0 38
    stub_smart_device /dev/sdb sat PASSED 8 0 0 39

    run_module smart

    [ "$(module_status smart)" = "WARNING" ]
    count=$(state_get '.modules["smart"].issues | length')
    [ "$count" = "1" ]
    contexts=$(module_issue_contexts smart)
    [[ "$contexts" == *"/dev/sdb"* ]]
}

@test "a device not reporting PASSED is flagged" {
    stub_smart_device /dev/sda sat FAILED 0 0 0 38

    run_module smart

    [ "$(module_status smart)" = "WARNING" ]
    [ "$(module_reason smart)" = "SMART_HEALTH_NOT_PASSED" ]
}

@test "a hot device is flagged" {
    stub_smart_device /dev/sda sat PASSED 0 0 0 70

    run_module smart

    [ "$(module_status smart)" = "WARNING" ]
    contexts=$(module_issue_contexts smart)
    [[ "$contexts" == *"temp=70C"* ]]
}

@test "nvme devices are handled through their own attribute shape" {
    stub_smart_device /dev/nvme0 nvme PASSED 0 0 3 45

    run_module smart

    [ "$(module_status smart)" = "WARNING" ]
    contexts=$(module_issue_contexts smart)
    [[ "$contexts" == *"/dev/nvme0"* ]]
    [[ "$contexts" == *"media_errors=3"* ]]
}

@test "smartctl missing is a WARNING, never a failure" {
    cp -r "$STUB_BIN_DIR" "${TEST_TMP_DIR}/stubs"
    rm -f "${TEST_TMP_DIR}/stubs/smartctl"

    PATH="${TEST_TMP_DIR}/stubs:/usr/bin:/bin" run_module smart

    [ "$(module_status smart)" = "WARNING" ]
    [ "$(module_reason smart)" = "SMART_TOOL_MISSING" ]
}

@test "an empty device scan is a WARNING, never a failure" {
    : > "$STUB_SMART_DEVICES"

    run_module smart

    [ "$(module_status smart)" = "WARNING" ]
    [ "$(module_reason smart)" = "SMART_SCAN_FAILED" ]
}

@test "smart never returns FAILED whatever it finds" {
    # Every dimension bad at once: health, sectors, and temperature.
    stub_smart_device /dev/sda sat FAILED 999 999 999 90

    run_module smart

    [ "$(module_status smart)" != "FAILED" ]
}
