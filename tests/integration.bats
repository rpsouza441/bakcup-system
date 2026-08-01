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
    [ "$(jq -r '.modules["docker-stop"].status' "$result_file")" = "SUCCESS" ]
    [ "$(jq -r '.modules["rsync"].status' "$result_file")" = "SUCCESS" ]
    [ "$(jq -r '.modules["docker-start"].status' "$result_file")" = "SUCCESS" ]
    [ "$(jq -r '.aggregate.docker_status' "$result_file")" = "SUCCESS" ]

    # The containers are back up and no capture state is left behind.
    stub_is_running c1
    stub_is_running c2
    [ ! -f "$DOCKER_STATE_FILE" ]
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
