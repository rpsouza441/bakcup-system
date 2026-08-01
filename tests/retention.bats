#!/usr/bin/env bats
# =============================================================================
# retention.bats - OD-03, OD-04: pruning that never removes the last backup
# =============================================================================

load 'test_helper/common'
load 'test_helper/localflow'
load 'test_helper/cloud'

setup() {
    backup_test_setup
    localflow_test_setup
    cloud_test_setup
    load_backup_libs
    state_init_run "retention-test"
    log_init_run "retention-test"

    export TAR_RETENTION_DAYS_LOCAL=4
    export TAR_RETENTION_DAYS_REMOTE=7
    export PARTIAL_MAX_AGE_HOURS=24
    export DAILY_BACKUP_RETENTION=5
    export CLEANUP_MIN_KEEP_DAILY=2
    export LOG_DIR="${TEST_TMP_DIR}/logs"
    mkdir -p "$LOG_DIR"
}

teardown() {
    backup_test_teardown
}

@test "old local archives are removed and the newest is kept" {
    seed_local_archive "backup_host_2026-07-01T06-00-00.tar.gz" 20
    seed_local_archive "backup_host_2026-07-10T06-00-00.tar.gz" 10
    seed_local_archive "backup_host_2026-07-26T06-00-00.tar.gz" 0

    run_module retention

    [ ! -f "${ARCHIVE_DIR}/backup_host_2026-07-01T06-00-00.tar.gz" ]
    [ ! -f "${ARCHIVE_DIR}/backup_host_2026-07-10T06-00-00.tar.gz" ]
    [ -f "${ARCHIVE_DIR}/backup_host_2026-07-26T06-00-00.tar.gz" ]
}

@test "the newest local archive survives even when older than the limit" {
    # The only copy there is, and it is ancient. Deleting it would leave nothing.
    seed_local_archive "backup_host_2026-01-01T06-00-00.tar.gz" 200

    run_module retention

    [ -f "${ARCHIVE_DIR}/backup_host_2026-01-01T06-00-00.tar.gz" ]
    codes=$(module_issue_codes retention)
    [[ "$codes" == *"RETENTION_KEPT_LAST_VALID"* ]]
}

@test "legacy V2 archive names are still managed" {
    seed_local_archive "backup_20260701_060000.tar.gz" 20
    seed_local_archive "backup_host_2026-07-26T06-00-00.tar.gz" 0

    run_module retention

    [ ! -f "${ARCHIVE_DIR}/backup_20260701_060000.tar.gz" ]
}

@test "a removed archive takes its manifest with it" {
    seed_local_archive "backup_host_2026-07-01T06-00-00.tar.gz" 20
    printf '{}' > "${ARCHIVE_DIR}/backup_host_2026-07-01T06-00-00.tar.gz.manifest.json"
    seed_local_archive "backup_host_2026-07-26T06-00-00.tar.gz" 0

    run_module retention

    [ ! -f "${ARCHIVE_DIR}/backup_host_2026-07-01T06-00-00.tar.gz.manifest.json" ]
}

@test "remains of an interrupted compression are cleaned up" {
    printf 'partial\n' > "${ARCHIVE_DIR}/backup_host_2026-07-26T06-00-00.tar.gz.inprogress"

    run_module retention

    [ ! -f "${ARCHIVE_DIR}/backup_host_2026-07-26T06-00-00.tar.gz.inprogress" ]
}

@test "old remote archives are removed and the newest remote is kept" {
    seed_remote_archive "backup_host_2026-06-01T06-00-00.tar.gz" 40
    seed_remote_archive "backup_host_2026-07-25T06-00-00.tar.gz" 1

    run_module retention

    [ ! -f "$(remote_final 'backup_host_2026-06-01T06-00-00.tar.gz')" ]
    [ -f "$(remote_final 'backup_host_2026-07-25T06-00-00.tar.gz')" ]
}

@test "the newest remote archive survives even when older than the limit (OD-03)" {
    # Criterion 5: retention protects the last valid remote backup.
    seed_remote_archive "backup_host_2026-01-01T06-00-00.tar.gz" 200

    run_module retention

    [ -f "$(remote_final 'backup_host_2026-01-01T06-00-00.tar.gz')" ]
    contexts=$(module_issue_contexts retention)
    [[ "$contexts" == *"remote"* ]]
}

@test "stale staging objects are removed (OD-04)" {
    seed_remote_partial "backup_host_old.tar.gz" 48

    run_module retention

    [ ! -f "$(remote_partial 'backup_host_old.tar.gz')" ]
    codes=$(module_issue_codes retention)
    [[ "$codes" == *"RETENTION_PARTIAL_REMOVED"* ]]
}

@test "a recent staging object is left alone, in case an upload is in flight" {
    seed_remote_partial "backup_host_current.tar.gz" 1

    run_module retention

    [ -f "$(remote_partial 'backup_host_current.tar.gz')" ]
}

@test "staging objects are pruned independently of final ones (OD-04)" {
    # A stale partial goes even though the only final archive must be kept.
    seed_remote_archive "backup_host_2026-01-01T06-00-00.tar.gz" 200
    seed_remote_partial "backup_host_stale.tar.gz" 48

    run_module retention

    [ -f "$(remote_final 'backup_host_2026-01-01T06-00-00.tar.gz')" ]
    [ ! -f "$(remote_partial 'backup_host_stale.tar.gz')" ]
}

@test "an unreachable remote still prunes locally and warns" {
    seed_local_archive "backup_host_2026-07-01T06-00-00.tar.gz" 20
    seed_local_archive "backup_host_2026-07-26T06-00-00.tar.gz" 0
    export STUB_RCLONE_UNREACHABLE=1

    run_module retention

    [ "$(module_status retention)" = "WARNING" ]
    [ "$(module_reason retention)" = "RETENTION_REMOTE_UNAVAILABLE" ]
    [ ! -f "${ARCHIVE_DIR}/backup_host_2026-07-01T06-00-00.tar.gz" ]
}

@test "dated incremental folders honour the minimum keep" {
    for d in 2026-07-01 2026-07-02 2026-07-03 2026-07-04; do
        mkdir -p "${DATA_DEST}/${d}"
        touch -d "$d" "${DATA_DEST}/${d}"
    done
    mkdir -p "${DATA_DEST}/Atual"

    run_module retention

    remaining=$(find "$DATA_DEST" -mindepth 1 -maxdepth 1 -type d \
        -regextype posix-extended -regex '.*/[0-9]{4}-[0-9]{2}-[0-9]{2}' | wc -l)
    [ "$remaining" -eq 2 ]
    [ -d "${DATA_DEST}/Atual" ]
}

@test "legacy day-of-month folders are also pruned (D-93)" {
    mkdir -p "${DATA_DEST}/07" "${DATA_DEST}/08" "${DATA_DEST}/09" "${DATA_DEST}/10"
    touch -d '2026-05-07' "${DATA_DEST}/07"
    touch -d '2026-05-08' "${DATA_DEST}/08"
    touch -d '2026-05-09' "${DATA_DEST}/09"
    touch -d '2026-05-10' "${DATA_DEST}/10"

    run_module retention

    # Two oldest gone, two newest kept by the minimum.
    [ ! -d "${DATA_DEST}/07" ]
    [ -d "${DATA_DEST}/10" ]
}

@test "the primary mirror is never a candidate" {
    mkdir -p "${DATA_DEST}/Atual"
    touch -d '2020-01-01' "${DATA_DEST}/Atual"
    export CLEANUP_MIN_KEEP_DAILY=0

    run_module retention

    [ -d "${DATA_DEST}/Atual" ]
}

@test "every removal is recorded individually" {
    seed_local_archive "backup_host_2026-07-01T06-00-00.tar.gz" 20
    seed_local_archive "backup_host_2026-07-26T06-00-00.tar.gz" 0
    seed_remote_archive "backup_host_2026-06-01T06-00-00.tar.gz" 40
    seed_remote_archive "backup_host_2026-07-25T06-00-00.tar.gz" 1

    run_module retention

    codes=$(module_issue_codes retention)
    [[ "$codes" == *"RETENTION_LOCAL_REMOVED"* ]]
    [[ "$codes" == *"RETENTION_REMOTE_REMOVED"* ]]

    metrics_local=$(state_get '.modules["retention"].metrics.local_removed')
    metrics_remote=$(state_get '.modules["retention"].metrics.remote_removed')
    [ "$metrics_local" -ge 1 ]
    [ "$metrics_remote" -ge 1 ]
}

@test "retention never returns FAILED" {
    # Tidying up must not invalidate a backup that succeeded.
    export STUB_RCLONE_UNREACHABLE=1
    rm -rf "$ARCHIVE_DIR"

    run_module retention

    [ "$(module_status retention)" != "FAILED" ]
}
