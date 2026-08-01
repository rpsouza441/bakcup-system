#!/usr/bin/env bats
# =============================================================================
# docker-lifecycle.bats - runner-level guarantees (DOCK-04, DOCK-05, TEST-02)
# =============================================================================
#
# These are the tests that matter most: they prove containers come back even
# when the run does not finish normally.
# =============================================================================

load 'test_helper/common'
load 'test_helper/docker'
load 'test_helper/localflow'
load 'test_helper/cloud'

setup() {
    backup_test_setup
    docker_test_setup
    # bin/backup-run now runs the real local flow and the archive/upload path
    # too, so their stubs and config are needed for the end-to-end test below.
    localflow_test_setup
    cloud_test_setup
    stub_free_space_gb 500
    printf 'payload\n' > "${DATA_SOURCE}/file"
    # The real rsync, so the pipeline actually produces a snapshot for the
    # archive to compress. The stub only reports statistics.
    localflow_use_real_rsync
}

teardown() {
    backup_test_teardown
    if [ -n "${BG_PID:-}" ]; then
        kill -9 "$BG_PID" 2>/dev/null || true
    fi
    return 0
}

@test "full pipeline restores containers after a successful snapshot (DOCK-04)" {
    stub_container c1 app-one 1
    stub_container c2 app-two 1

    run "${REPO_ROOT}/bin/backup-run" lifecycle-ok
    [ "$status" -eq 0 ]

    stub_is_running c1
    stub_is_running c2

    result="${BACKUP_STATE_DIR}/runs/lifecycle-ok/result.json"
    [ "$(jq -r '.modules["docker-stop"].status' "$result")" = "SUCCESS" ]
    [ "$(jq -r '.modules["docker-start"].status' "$result")" = "SUCCESS" ]
}

@test "docker-start runs as a finalizer after an upstream failure" {
    load_backup_libs
    state_init_run "finalizer-after-failure"
    log_init_run "finalizer-after-failure"

    stub_container c1 app-one 1

    register_module docker-stop --script "${REPO_ROOT}/modules/docker-stop.sh"
    register_module snapshot --depends docker-stop --script "${FIXTURES_DIR}/fail.sh"
    register_module docker-start --finalizer --script "${REPO_ROOT}/modules/docker-start.sh"

    run_pipeline_modules
    run_finalizers

    [ "$(state_get '.modules["snapshot"].status')" = "FAILED" ]
    [ "$(state_get '.modules["docker-start"].status')" = "SUCCESS" ]
    stub_is_running c1
}

@test "containers are restored when the run is interrupted by SIGTERM (TEST-02)" {
    stub_container c1 app-one 1
    stub_container c2 app-two 1

    # Stop the containers first, then interrupt a slow module while they are
    # down: the trap must still bring them back.
    (
        cd "$REPO_ROOT" || exit 1
        # shellcheck disable=SC1091
        source lib/reason-codes.sh
        # shellcheck disable=SC1091
        source lib/logging.sh
        # shellcheck disable=SC1091
        source lib/state.sh
        # shellcheck disable=SC1091
        source lib/runner.sh

        state_init_run "sigterm-docker"
        log_init_run "sigterm-docker"

        register_module docker-stop --script "${REPO_ROOT}/modules/docker-stop.sh"
        register_module slow --depends docker-stop --script "${FIXTURES_DIR}/slow.sh"
        register_module docker-start --finalizer --script "${REPO_ROOT}/modules/docker-start.sh"

        install_finalizer_trap
        run_single_module docker-stop
        FAKE_SLOW_SECONDS=30 run_single_module slow
    ) &
    BG_PID=$!

    # Wait until the stop phase has actually taken the containers down.
    for _ in $(seq 1 50); do
        if [ -f "$DOCKER_STATE_FILE" ] && ! stub_is_running c1; then
            break
        fi
        sleep 0.2
    done

    ! stub_is_running c1

    kill -TERM "$BG_PID"
    wait "$BG_PID" 2>/dev/null || true

    # The whole point: interrupted mid-run, the containers are back up.
    stub_is_running c1
    stub_is_running c2

    result="${BACKUP_STATE_DIR}/runs/sigterm-docker/result.json"
    [ "$(jq -r '.modules["docker-start"].status' "$result")" = "SUCCESS" ]
}

@test "simulated systemd stop: standalone recover restores after the run is killed" {
    stub_container c1 app-one 1

    (
        cd "$REPO_ROOT" || exit 1
        # shellcheck disable=SC1091
        source lib/reason-codes.sh
        # shellcheck disable=SC1091
        source lib/logging.sh
        # shellcheck disable=SC1091
        source lib/state.sh
        # shellcheck disable=SC1091
        source lib/runner.sh

        state_init_run "sigkill-docker"
        log_init_run "sigkill-docker"

        register_module docker-stop --script "${REPO_ROOT}/modules/docker-stop.sh"
        register_module slow --depends docker-stop --script "${FIXTURES_DIR}/slow.sh"

        run_single_module docker-stop
        FAKE_SLOW_SECONDS=30 run_single_module slow
    ) &
    BG_PID=$!

    for _ in $(seq 1 50); do
        if [ -f "$DOCKER_STATE_FILE" ] && ! stub_is_running c1; then
            break
        fi
        sleep 0.2
    done

    # SIGKILL leaves no chance for any in-process recovery: this is the case
    # ExecStopPost exists for.
    kill -9 "$BG_PID" 2>/dev/null || true
    pkill -9 -f 'fixtures/modules/slow.sh' 2>/dev/null || true
    wait "$BG_PID" 2>/dev/null || true

    ! stub_is_running c1
    [ -f "$DOCKER_STATE_FILE" ]

    run "${REPO_ROOT}/bin/docker-recover" --state "$DOCKER_STATE_FILE"

    [ "$status" -eq 0 ]
    stub_is_running c1
}

@test "a stop WARNING does not prevent the finalizer from restoring containers" {
    load_backup_libs
    state_init_run "warn-then-restore"
    log_init_run "warn-then-restore"

    stub_container c1 stubborn 1 refuse_stop
    stub_container c2 polite 1

    register_module docker-stop --script "${REPO_ROOT}/modules/docker-stop.sh"
    register_module docker-start --finalizer --script "${REPO_ROOT}/modules/docker-start.sh"

    run_pipeline_modules
    run_finalizers

    [ "$(state_get '.modules["docker-stop"].status')" = "WARNING" ]
    [ "$(state_get '.modules["docker-start"].status')" = "SUCCESS" ]
    stub_is_running c1
    stub_is_running c2
}
