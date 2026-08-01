#!/usr/bin/env bats
# =============================================================================
# rsync.bats - LOCAL-04: exit codes, per-file errors, statistics
# =============================================================================
#
# The stub rsync covers the exit-code matrix and stderr parsing deterministically.
# The real rsync covers the happy path and statistics parsing, because the value
# of parsing the --stats block is that it matches what rsync actually prints.
# =============================================================================

load 'test_helper/common'
load 'test_helper/localflow'

setup() {
    backup_test_setup
    localflow_test_setup
    load_backup_libs
    state_init_run "rsync-test"
    log_init_run "rsync-test"

    printf 'hello\n' > "${DATA_SOURCE}/file-a"
    mkdir -p "${DATA_SOURCE}/sub"
    printf 'world\n' > "${DATA_SOURCE}/sub/file-b"

    stub_free_space_gb 500
}

teardown() {
    backup_test_teardown
}

# Runs the module with the real rsync, keeping the other stubs (notably df,
# without which the destination mount check would refuse to run).
run_real_rsync() {
    localflow_use_real_rsync
    run_module rsync
}

@test "exit 0 yields SUCCESS" {
    export STUB_RSYNC_EXIT=0

    run_module rsync

    [ "$(module_status rsync)" = "SUCCESS" ]
}

@test "exit 24 (vanished source files) is a WARNING, not a failure" {
    export STUB_RSYNC_EXIT=24

    run_module rsync

    [ "$(module_status rsync)" = "WARNING" ]
    [ "$(module_reason rsync)" = "RSYNC_SOURCE_VANISHED" ]
}

@test "exit 23 (partial transfer) is a WARNING and the snapshot stays usable" {
    export STUB_RSYNC_EXIT=23

    run_module rsync

    [ "$(module_status rsync)" = "WARNING" ]
    [ "$(module_reason rsync)" = "RSYNC_PARTIAL_TRANSFER" ]
}

@test "exit 25 (max-delete reached) is a WARNING" {
    export STUB_RSYNC_EXIT=25

    run_module rsync

    [ "$(module_status rsync)" = "WARNING" ]
    [ "$(module_reason rsync)" = "RSYNC_MAX_DELETE_REACHED" ]
}

@test "any other non-zero exit is FAILED" {
    export STUB_RSYNC_EXIT=11

    run_module rsync

    [ "$(module_status rsync)" = "FAILED" ]
    [ "$(module_reason rsync)" = "RSYNC_EXIT_NONZERO" ]
}

@test "a source file named error.log does not cause a failure (V2 regression)" {
    # V2 ran `grep -qi "error\|failed"` over the transfer log, so a file with
    # this name was reported as a backup problem. The stub writes exactly such
    # entries into the transfer log.
    printf 'log contents\n' > "${DATA_SOURCE}/error.log"
    printf 'csv\n' > "${DATA_SOURCE}/failed_records.csv"
    export STUB_RSYNC_EXIT=0

    run_module rsync

    [ "$(module_status rsync)" = "SUCCESS" ]
    count=$(state_get '.modules["rsync"].issues | length')
    [ "$count" = "0" ]
}

@test "files rsync reported errors for are named individually" {
    export STUB_RSYNC_EXIT=23
    export STUB_RSYNC_ERROR_FILES="/srv/DATA/one.bin /srv/DATA/two.bin"

    run_module rsync

    contexts=$(module_issue_contexts rsync)
    [[ "$contexts" == *"/srv/DATA/one.bin"* ]]
    [[ "$contexts" == *"/srv/DATA/two.bin"* ]]
    codes=$(module_issue_codes rsync)
    [[ "$codes" == *"RSYNC_FILE_ERROR"* ]]
}

@test "the per-file issue list is capped with a truncation note" {
    files=""
    for i in $(seq 1 10); do
        files="$files /srv/DATA/file-${i}.bin"
    done
    export STUB_RSYNC_EXIT=23
    export STUB_RSYNC_ERROR_FILES="$files"
    export RSYNC_MAX_ISSUE_FILES=3

    run_module rsync

    codes=$(module_issue_codes rsync)
    [[ "$codes" == *"RSYNC_ISSUES_TRUNCATED"* ]]

    named=$(module_issue_codes rsync | grep -c '^RSYNC_FILE_ERROR$' || true)
    [ "$named" -eq 3 ]
}

@test "statistics are recorded as metrics rather than parsed from prose" {
    export STUB_RSYNC_EXIT=0

    run_module rsync

    transferred=$(state_get '.modules["rsync"].metrics.files_transferred')
    deleted=$(state_get '.modules["rsync"].metrics.files_deleted')
    [ "$transferred" = "45" ]
    [ "$deleted" = "3" ]
}

@test "a missing statistics block is recorded but not fatal" {
    export STUB_RSYNC_EXIT=0
    export STUB_RSYNC_NO_STATS=1

    run_module rsync

    [ "$(module_status rsync)" = "SUCCESS" ]
    codes=$(module_issue_codes rsync)
    [[ "$codes" == *"RSYNC_STATS_UNPARSEABLE"* ]]
}

@test "an unmounted destination refuses to write anything" {
    # df reporting "/" means the backup disk is not mounted. Writing there
    # would fill the root filesystem.
    export STUB_DF_MOUNT="/"

    run_module rsync

    [ "$(module_status rsync)" = "FAILED" ]
    [ "$(module_reason rsync)" = "RSYNC_DEST_NOT_MOUNTED" ]
    # Nothing was attempted.
    ! grep -q '^rsync ' "$STUB_CALL_LOG"
}

@test "an unreadable source refuses to run" {
    export DATA_SOURCE="${TEST_TMP_DIR}/no-such-source"
    printf 'DATA_SOURCE="%s"\nDATA_DEST="%s"\n' "$DATA_SOURCE" "$DATA_DEST" > "$BACKUP_CONFIG"

    run_module rsync

    [ "$(module_status rsync)" = "FAILED" ]
    [ "$(module_reason rsync)" = "RSYNC_SOURCE_MISSING" ]
}

@test "a configured but missing exclude file refuses to run" {
    printf 'DATA_SOURCE="%s"\nDATA_DEST="%s"\nRSYNC_EXCLUDE_FILE="%s"\n' \
        "$DATA_SOURCE" "$DATA_DEST" "${TEST_TMP_DIR}/missing-EXCLUDE" > "$BACKUP_CONFIG"

    run_module rsync

    [ "$(module_status rsync)" = "FAILED" ]
    [ "$(module_reason rsync)" = "RSYNC_EXCLUDE_MISSING" ]
    ! grep -q '^rsync ' "$STUB_CALL_LOG"
}

@test "--progress is not passed and --stats is" {
    export STUB_RSYNC_EXIT=0

    run_module rsync

    ! grep -q -- '--progress' "$STUB_CALL_LOG"
    grep -q -- '--stats' "$STUB_CALL_LOG"
}

@test "--ignore-errors is not passed (D-75)" {
    export STUB_RSYNC_EXIT=0

    run_module rsync

    ! grep -q -- '--ignore-errors' "$STUB_CALL_LOG"
}

@test "the backup directory is dated rather than day-of-month" {
    export STUB_RSYNC_EXIT=0

    run_module rsync

    today=$(date +%F)
    grep -q -- "--backup-dir=${DATA_DEST}/${today}" "$STUB_CALL_LOG"
}

# -----------------------------------------------------------------------------
# Real rsync
# -----------------------------------------------------------------------------

@test "real rsync copies the source into Atual" {
    run_real_rsync

    [ "$(module_status rsync)" = "SUCCESS" ]
    [ -f "${DATA_DEST}/Atual/file-a" ]
    [ -f "${DATA_DEST}/Atual/sub/file-b" ]
}

@test "real rsync statistics parse into metrics" {
    run_real_rsync

    total=$(state_get '.modules["rsync"].metrics.files_total')
    # Whatever the exact count, it must be a number rather than empty.
    [ -n "$total" ]
    [ "$total" != "null" ]
    [[ "$total" =~ ^[0-9]+$ ]]
}

@test "real rsync moves replaced files into the dated backup directory" {
    run_real_rsync
    [ "$(module_status rsync)" = "SUCCESS" ]

    # Change the source, then snapshot again: the previous version must be
    # preserved under the dated folder.
    printf 'changed\n' > "${DATA_SOURCE}/file-a"
    run_real_rsync

    today=$(date +%F)
    [ -f "${DATA_DEST}/${today}/file-a" ]
    grep -q hello "${DATA_DEST}/${today}/file-a"
    grep -q changed "${DATA_DEST}/Atual/file-a"
}

@test "real rsync deletes from the snapshot what was deleted at the source" {
    run_real_rsync
    rm "${DATA_SOURCE}/file-a"
    run_real_rsync

    [ ! -f "${DATA_DEST}/Atual/file-a" ]
}

@test "real rsync writes a transfer log inside the run's log directory" {
    run_real_rsync

    [ -f "${BACKUP_RUN_LOG_DIR}/modules/rsync-transfer.log" ]
}
