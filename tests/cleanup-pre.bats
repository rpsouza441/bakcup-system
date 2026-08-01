#!/usr/bin/env bats
# =============================================================================
# cleanup-pre.bats - preventive cleanup guardrails
# =============================================================================

load 'test_helper/common'
load 'test_helper/localflow'

setup() {
    backup_test_setup
    localflow_test_setup
    load_backup_libs
    state_init_run "cleanup-test"
    log_init_run "cleanup-test"

    # The primary mirror plus four dated incrementals, oldest first.
    mkdir -p "${DATA_DEST}/Atual"
    for d in 2026-07-20 2026-07-21 2026-07-22 2026-07-23; do
        mkdir -p "${DATA_DEST}/${d}"
        printf 'payload\n' > "${DATA_DEST}/${d}/file"
    done
    # Distinct mtimes so "oldest first" is deterministic.
    touch -d '2026-07-20' "${DATA_DEST}/2026-07-20"
    touch -d '2026-07-21' "${DATA_DEST}/2026-07-21"
    touch -d '2026-07-22' "${DATA_DEST}/2026-07-22"
    touch -d '2026-07-23' "${DATA_DEST}/2026-07-23"
}

teardown() {
    backup_test_teardown
}

@test "plenty of free space means nothing is removed" {
    stub_free_space_gb 500

    run_module cleanup-pre

    [ "$(module_status cleanup-pre)" = "SUCCESS" ]
    [ -d "${DATA_DEST}/2026-07-20" ]
    [ -d "${DATA_DEST}/Atual" ]
}

@test "low space removes the oldest folders first until the threshold is met" {
    # Starts at 10GB and each df call reports 30GB more, simulating space being
    # reclaimed as folders go.
    stub_free_space_gb 10 $((30 * 1024 * 1024))
    export MIN_FREE_GB=50

    run_module cleanup-pre

    [ "$(module_status cleanup-pre)" = "SUCCESS" ]
    [ "$(module_reason cleanup-pre)" = "CLEANUP_FREED_SPACE" ]
    # The oldest went first.
    [ ! -d "${DATA_DEST}/2026-07-20" ]
    # The newest survived.
    [ -d "${DATA_DEST}/2026-07-23" ]
}

@test "the primary mirror is never removed" {
    # Space never recovers, so the module will remove everything it is allowed
    # to. Atual must still be standing.
    stub_free_space_gb 1
    export MIN_FREE_GB=500
    export CLEANUP_MIN_KEEP_DAILY=0

    run_module cleanup-pre

    [ -d "${DATA_DEST}/Atual" ]
}

@test "the minimum number of dated folders is always kept" {
    stub_free_space_gb 1
    export MIN_FREE_GB=500
    export CLEANUP_MIN_KEEP_DAILY=2

    run_module cleanup-pre

    remaining=$(find "$DATA_DEST" -mindepth 1 -maxdepth 1 -type d \
        -regextype posix-extended -regex '.*/[0-9]{4}-[0-9]{2}-[0-9]{2}' | wc -l)
    [ "$remaining" -eq 2 ]
    [ -d "${DATA_DEST}/2026-07-22" ]
    [ -d "${DATA_DEST}/2026-07-23" ]
}

@test "being unable to free enough space is a WARNING, not a failure" {
    stub_free_space_gb 1
    export MIN_FREE_GB=500

    run_module cleanup-pre

    [ "$(module_status cleanup-pre)" = "WARNING" ]
    [ "$(module_reason cleanup-pre)" = "CLEANUP_STILL_LOW_SPACE" ]
}

@test "nothing removable when only the minimum folders exist" {
    rm -rf "${DATA_DEST}/2026-07-20" "${DATA_DEST}/2026-07-21"
    stub_free_space_gb 1
    export MIN_FREE_GB=500
    export CLEANUP_MIN_KEEP_DAILY=2

    run_module cleanup-pre

    [ "$(module_status cleanup-pre)" = "WARNING" ]
    [ "$(module_reason cleanup-pre)" = "CLEANUP_NOTHING_REMOVABLE" ]
    [ -d "${DATA_DEST}/2026-07-22" ]
    [ -d "${DATA_DEST}/2026-07-23" ]
}

@test "every removal is recorded individually" {
    stub_free_space_gb 1
    export MIN_FREE_GB=500
    export CLEANUP_MIN_KEEP_DAILY=2

    run_module cleanup-pre

    codes=$(module_issue_codes cleanup-pre)
    [[ "$codes" == *"CLEANUP_REMOVED_DAILY"* ]]
    contexts=$(module_issue_contexts cleanup-pre)
    [[ "$contexts" == *"2026-07-20"* ]]
    [[ "$contexts" == *"2026-07-21"* ]]
}

@test "legacy day-of-month folders are also managed during the transition" {
    # Folders created by V2 must not become unmanaged after the rename (D-66).
    mkdir -p "${DATA_DEST}/07" "${DATA_DEST}/08"
    touch -d '2026-06-07' "${DATA_DEST}/07"
    touch -d '2026-06-08' "${DATA_DEST}/08"

    stub_free_space_gb 1
    export MIN_FREE_GB=500
    export CLEANUP_MIN_KEEP_DAILY=2

    run_module cleanup-pre

    contexts=$(module_issue_contexts cleanup-pre)
    [[ "$contexts" == *"07"* ]]
}

@test "non-backup directories are never candidates" {
    mkdir -p "${DATA_DEST}/important-stuff"
    stub_free_space_gb 1
    export MIN_FREE_GB=500
    export CLEANUP_MIN_KEEP_DAILY=0

    run_module cleanup-pre

    [ -d "${DATA_DEST}/important-stuff" ]
}
