#!/usr/bin/env bats
# =============================================================================
# local-flow.bats - pipeline-level properties (LOCAL-05, criteria 4 and 5)
# =============================================================================

load 'test_helper/common'
load 'test_helper/docker'
load 'test_helper/localflow'

setup() {
    backup_test_setup
    docker_test_setup
    localflow_test_setup
    load_backup_libs
    state_init_run "local-flow"
    log_init_run "local-flow"

    printf 'payload\n' > "${DATA_SOURCE}/file"
    stub_free_space_gb 500
    stub_container c1 app-one 1

    MODULES="${REPO_ROOT}/modules"
}

teardown() {
    backup_test_teardown
}

register_full_pipeline() {
    register_module preflight --script "${MODULES}/preflight.sh"
    register_module storage --depends preflight --script "${MODULES}/storage.sh"
    register_module preflight-paths --depends storage --script "${MODULES}/preflight-paths.sh"
    register_module smart --depends preflight --dimension none --script "${MODULES}/smart.sh"
    register_module cleanup-pre --depends preflight-paths --script "${MODULES}/cleanup-pre.sh"
    register_module docker-stop --depends preflight-paths --dimension docker \
        --script "${MODULES}/docker-stop.sh"
    register_module rsync --depends "docker-stop cleanup-pre" --script "${MODULES}/rsync.sh"
    register_module docker-start --finalizer --dimension docker \
        --script "${MODULES}/docker-start.sh"
    register_module email --finalizer --after-outcome --dimension none \
        --script "${FIXTURES_DIR}/succeed.sh"
}

@test "a failing preflight skips the whole local flow but still restores Docker" {
    # No config at all: preflight cannot pass.
    export BACKUP_CONFIG="${TEST_TMP_DIR}/absent.conf"

    register_full_pipeline
    run_pipeline_modules
    run_finalizers

    [ "$(module_status preflight)" = "FAILED" ]
    [ "$(module_status storage)" = "SKIPPED" ]
    [ "$(module_status preflight-paths)" = "SKIPPED" ]
    [ "$(module_status cleanup-pre)" = "SKIPPED" ]
    [ "$(module_status rsync)" = "SKIPPED" ]
    [ "$(module_reason rsync)" = "DEPENDENCY_FAILED" ]

    # The safety property from Phase 2 still holds.
    [ "$(module_status docker-start)" = "SUCCESS" ]
    [ "$(module_status email)" = "SUCCESS" ]
    stub_is_running c1
}

@test "an unavailable destination storage skips the snapshot (LOCAL-05 basis)" {
    DEST_MOUNT="${TEST_TMP_DIR}/storage2"
    mkdir -p "$DEST_MOUNT"
    export DATA_DEST="${DEST_MOUNT}/DATA"
    # The destination UUID is never registered, so it cannot be found.
    stub_config_storages "uuid-dest:${DEST_MOUNT}:storage2:1"

    register_full_pipeline
    run_pipeline_modules
    run_finalizers

    [ "$(module_status storage)" = "FAILED" ]
    [ "$(module_status docker-stop)" = "SKIPPED" ]
    [ "$(module_status rsync)" = "SKIPPED" ]
    [ "$(module_status docker-start)" = "SUCCESS" ]
    stub_is_running c1
}

@test "an unmounted destination is mounted before post-storage validation" {
    DEST_MOUNT="${TEST_TMP_DIR}/storage2"
    export DATA_DEST="${DEST_MOUNT}/backup-system-v3"
    mkdir -p "$DEST_MOUNT"
    stub_disk "uuid-dest" "/dev/sdb1" "$DEST_MOUNT" 0
    stub_config_storages "uuid-dest:${DEST_MOUNT}:storage2:1"
    stub_free_space_gb 500
    export STUB_DF_MOUNT_FROM_MOUNTED=1

    register_full_pipeline
    run_pipeline_modules
    run_finalizers

    [ "$(module_status preflight)" = "SUCCESS" ]
    [ "$(module_status storage)" = "SUCCESS" ]
    [ "$(module_status preflight-paths)" = "SUCCESS" ]
    [ "$(module_status docker-stop)" = "SUCCESS" ]
    [ "$(module_status rsync)" = "SUCCESS" ]
}

@test "invalid config fails before storage and still runs both finalizers" {
    printf 'DATA_SOURCE="unterminated\n' > "$BACKUP_CONFIG"

    register_full_pipeline
    run_pipeline_modules
    run_finalizers

    [ "$(module_status preflight)" = "FAILED" ]
    [ "$(module_status storage)" = "SKIPPED" ]
    [ "$(module_status docker-stop)" = "SKIPPED" ]
    [ "$(module_status docker-start)" = "SUCCESS" ]
    [ "$(module_status email)" = "SUCCESS" ]
    ! grep -Eq '^(blkid|fsck.ext4|mount )' "$STUB_CALL_LOG"
}

@test "a SMART alert never blocks the snapshot" {
    stub_smart_device /dev/sda sat FAILED 999 999 999 90

    register_full_pipeline
    run_pipeline_modules
    run_finalizers

    [ "$(module_status smart)" = "WARNING" ]
    [ "$(module_status rsync)" = "SUCCESS" ]
}

@test "docker-start runs immediately after rsync, with nothing in between" {
    # This is what keeps the downtime window around the snapshot only. Asserted
    # from the orchestrator log ordering rather than from wall-clock timing.
    register_full_pipeline
    run_pipeline_modules
    run_finalizers

    sequence=$(grep -oE "Module '[a-z-]+' finished|Starting module: [a-z-]+" \
        "${BACKUP_RUN_LOG_DIR}/orchestrator.log" | sed -E "s/.*: //; s/Module '([a-z-]+)' finished/\1-END/")

    # The event right after rsync finishing must be docker-start beginning.
    after_rsync=$(printf '%s\n' "$sequence" | grep -A1 '^rsync-END$' | tail -1)
    [ "$after_rsync" = "docker-start" ]
}

@test "containers are stopped only for the snapshot and up again afterwards" {
    register_full_pipeline
    run_pipeline_modules

    # Between stop and the finalizer the container is down.
    ! stub_is_running c1

    run_finalizers
    stub_is_running c1
}

@test "the full local flow succeeds end to end and produces a snapshot" {
    # Real rsync here: the assertion is that actual data lands in the snapshot.
    localflow_use_real_rsync

    register_full_pipeline
    run_pipeline_modules
    run_finalizers

    [ "$(module_status preflight)" = "SUCCESS" ]
    [ "$(module_status cleanup-pre)" = "SUCCESS" ]
    [ "$(module_status rsync)" = "SUCCESS" ]
    [ "$(module_status docker-start)" = "SUCCESS" ]

    [ -f "${DATA_DEST}/Atual/file" ]
}

@test "a failing snapshot leaves the aggregate FAILED but Docker restored" {
    export STUB_RSYNC_EXIT=11

    register_full_pipeline
    run_pipeline_modules
    run_finalizers

    [ "$(module_status rsync)" = "FAILED" ]
    [ "$(compute_dimension_aggregate backup)" = "FAILED" ]
    [ "$(compute_dimension_aggregate docker)" = "SUCCESS" ]
    stub_is_running c1
}

@test "a SMART alert is excluded from every aggregate dimension" {
    # A failing disk must be reported without degrading a status that means
    # "the backup is usable".
    stub_smart_device /dev/sda sat FAILED 999 999 999 90

    register_full_pipeline
    run_pipeline_modules
    run_finalizers

    [ "$(module_status smart)" = "WARNING" ]
    # The alert lands in the excluded dimension and nowhere else, so it cannot
    # degrade a status that means "the backup is usable".
    [ "$(compute_dimension_aggregate none)" = "WARNING" ]
    [ "$(compute_dimension_aggregate backup)" != "FAILED" ]
    [ "$(compute_dimension_aggregate docker)" = "SUCCESS" ]
}
