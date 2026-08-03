#!/usr/bin/env bats
# =============================================================================
# integration.bats - end-to-end bin/backup-run: fixture pipeline, flock
#                     rejection, and finalizer-on-signal contract
# =============================================================================

load 'test_helper/common'
load 'test_helper/docker'
load 'test_helper/localflow'
load 'test_helper/cloud'

setup() {
    backup_test_setup
    # bin/backup-run now stops containers, touches disks and uploads for real,
    # so the stubs are mandatory here: a routine `bats tests/` run must never
    # touch the host's Docker, filesystems or any remote.
    docker_test_setup
    localflow_test_setup
    cloud_test_setup
    stub_container c1 app-one 1
    stub_container c2 app-two 1
    stub_free_space_gb 500
    printf 'payload\n' > "${DATA_SOURCE}/file"
    # The real rsync, so the pipeline actually produces a snapshot for the
    # archive to compress. The stub only reports statistics.
    localflow_use_real_rsync
}

teardown() {
    backup_test_teardown
    # Best-effort cleanup of any background process left over from a signal
    # test. Must not be the last failing command: bats treats a non-zero
    # teardown as a test failure, and `[ -n "" ]` returns 1 when BG_PID is
    # unset, which would fail every test that never spawned one.
    if [ -n "${BG_PID:-}" ]; then
        kill -9 "$BG_PID" 2>/dev/null || true
    fi
    return 0
}

@test "bin/backup-run runs the full pipeline and restores containers" {
    run "${REPO_ROOT}/bin/backup-run" "20260721T140000+0000"
    [ "$status" -eq 0 ]

    result_file="${BACKUP_STATE_DIR}/runs/20260721T140000+0000/result.json"
    [ -f "$result_file" ]

    [ "$(jq -r '.modules["preflight"].status' "$result_file")" = "SUCCESS" ]
    [ "$(jq -r '.modules["preflight-paths"].status' "$result_file")" = "SUCCESS" ]
    [ "$(jq -r '.modules["docker-stop"].status' "$result_file")" = "SUCCESS" ]
    [ "$(jq -r '.modules["rsync"].status' "$result_file")" = "SUCCESS" ]
    [ "$(jq -r '.modules["docker-start"].status' "$result_file")" = "SUCCESS" ]
    [ "$(jq -r '.aggregate.docker_status' "$result_file")" = "SUCCESS" ]

    # The containers are back up and no capture state is left behind.
    stub_is_running c1
    stub_is_running c2
    [ ! -f "$DOCKER_STATE_FILE" ]
}

@test "missing destination UUID skips Docker and snapshot but still emails" {
    dest_mount="${TEST_TMP_DIR}/storage2"
    export DATA_DEST="${dest_mount}/backup-system-v3"
    mkdir -p "$dest_mount"
    stub_config_storages "missing-uuid:${dest_mount}:storage2:1"
    export STUB_DF_MOUNT_FROM_MOUNTED=1

    run "${REPO_ROOT}/bin/backup-run" "missing-storage"
    [ "$status" -eq 1 ]

    result_file="${BACKUP_STATE_DIR}/runs/missing-storage/result.json"
    [ "$(jq -r '.modules.storage.reason_code' "$result_file")" = "STORAGE_DEST_UNAVAILABLE" ]
    [ "$(jq -r '.modules["docker-stop"].status' "$result_file")" = "SKIPPED" ]
    [ "$(jq -r '.modules.rsync.status' "$result_file")" = "SKIPPED" ]
    [ "$(jq -r '.modules.email.status' "$result_file")" != "PENDING" ]
    [ ! -e "${DATA_DEST}/Atual" ]
}

@test "missing separate archive storage preserves snapshot and fails archive explicitly" {
    dest_mount="${TEST_TMP_DIR}/storage2"
    archive_mount="${TEST_TMP_DIR}/storage1"
    export DATA_DEST="${dest_mount}/backup-system-v3"
    export ARCHIVE_DIR="${archive_mount}/backup-system-v3-archive"
    mkdir -p "$dest_mount" "$archive_mount"
    stub_disk "uuid-dest" "/dev/sdb1" "$dest_mount" 0
    stub_config_storages \
        "uuid-dest:${dest_mount}:storage2:1" \
        "missing-archive:${archive_mount}:storage1:0"
    stub_free_space_gb 500
    export STUB_DF_MOUNT_FROM_MOUNTED=1

    run "${REPO_ROOT}/bin/backup-run" "missing-archive-storage"
    [ "$status" -eq 1 ]

    result_file="${BACKUP_STATE_DIR}/runs/missing-archive-storage/result.json"
    [ "$(jq -r '.modules.storage.status' "$result_file")" = "WARNING" ]
    [ "$(jq -r '.modules.rsync.status' "$result_file")" = "SUCCESS" ]
    [ "$(jq -r '.modules.archive.status' "$result_file")" = "FAILED" ]
    [ "$(jq -r '.modules.archive.reason_code' "$result_file")" = "ARCHIVE_DEST_NOT_MOUNTED" ]
    [ "$(jq -r '.aggregate.backup_status' "$result_file")" = "WARNING" ]
    [ "$(jq -r '.aggregate.archive_status' "$result_file")" = "FAILED" ]
    [ "$(jq -r '.aggregate.docker_status' "$result_file")" = "SUCCESS" ]
    [ -f "${DATA_DEST}/Atual/file" ]
    [ ! -e "$ARCHIVE_DIR" ]
    stub_is_running c1
    stub_is_running c2
}

@test "log directory contains orchestrator.log and one log file per module" {
    "${REPO_ROOT}/bin/backup-run" "20260721T140001+0000" >/dev/null || true

    run_log_dir="${BACKUP_LOG_DIR}/runs/20260721T140001+0000"
    [ -f "${run_log_dir}/orchestrator.log" ]
    [ -f "${run_log_dir}/modules/preflight.log" ]
    [ -f "${run_log_dir}/modules/docker-stop.log" ]
    [ -f "${run_log_dir}/modules/rsync.log" ]
    [ -f "${run_log_dir}/modules/docker-start.log" ]
    grep -q "Captured 2 running container" "${run_log_dir}/modules/docker-stop.log"
}

@test "a failing snapshot does not prevent containers from being restored" {
    # The production failure this project exists to fix: an upstream module
    # dying must not leave containers down.
    run env SNAPSHOT_SCRIPT="${FIXTURES_DIR}/fail.sh" \
        "${REPO_ROOT}/bin/backup-run" "20260721T140003+0000"
    [ "$status" -eq 1 ]

    result_file="${BACKUP_STATE_DIR}/runs/20260721T140003+0000/result.json"
    [ "$(jq -r '.modules["rsync"].status' "$result_file")" = "FAILED" ]
    [ "$(jq -r '.modules["docker-start"].status' "$result_file")" = "SUCCESS" ]
    [ "$(jq -r '.aggregate.backup_status' "$result_file")" = "FAILED" ]
    [ "$(jq -r '.aggregate.docker_status' "$result_file")" = "SUCCESS" ]

    stub_is_running c1
    stub_is_running c2
}

@test "a second concurrent run is rejected by flock while the first holds the lock" {
    (
        exec 9>"${BACKUP_RUNTIME_DIR}/backup.lock"
        flock 9
        sleep 3
    ) &
    BG_PID=$!
    sleep 1

    run "${REPO_ROOT}/bin/backup-run" "20260721T140002+0000"

    [ "$status" -eq 2 ]
    [[ "$output" == *"another run already holds the lock"* ]]

    wait "$BG_PID" 2>/dev/null || true
}

@test "SIGTERM during a slow module still results in finalizers running" {
    MODULES_DIR="$FIXTURES_DIR"
    export MODULES_DIR

    (
        cd "$REPO_ROOT" || exit 1
        source lib/reason-codes.sh
        source lib/logging.sh
        source lib/state.sh
        source lib/runner.sh

        state_init_run "sigterm-test"
        log_init_run "sigterm-test"

        register_module slow --script "${FIXTURES_DIR}/slow.sh"
        register_module finalizer --finalizer --script "${FIXTURES_DIR}/succeed.sh"

        install_finalizer_trap
        FAKE_SLOW_SECONDS=10 run_single_module slow
    ) &
    BG_PID=$!

    sleep 1
    kill -TERM "$BG_PID"
    wait "$BG_PID" 2>/dev/null || true

    result_file="${BACKUP_STATE_DIR}/runs/sigterm-test/result.json"
    [ -f "$result_file" ]

    finalizer_status=$(jq -r '.modules["finalizer"].status' "$result_file")
    [ "$finalizer_status" = "SUCCESS" ]
}
