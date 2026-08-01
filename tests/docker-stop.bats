#!/usr/bin/env bats
# =============================================================================
# docker-stop.bats - capture and stop behaviour (DOCK-01, DOCK-02, D-44)
# =============================================================================

load 'test_helper/common'
load 'test_helper/docker'

setup() {
    backup_test_setup
    docker_test_setup
    load_backup_libs
    state_init_run "docker-stop-test"
    log_init_run "docker-stop-test"
    MODULES_DIR="${REPO_ROOT}/modules"
}

teardown() {
    backup_test_teardown
}

run_stop_module() {
    register_module docker-stop --script "${REPO_ROOT}/modules/docker-stop.sh"
    run_single_module docker-stop
}

@test "capture records exactly the running containers" {
    stub_container c1 app-one 1
    stub_container c2 app-two 1

    run_stop_module

    [ -f "$DOCKER_STATE_FILE" ]
    count=$(jq -r '.containers | length' "$DOCKER_STATE_FILE")
    [ "$count" = "2" ]

    names=$(jq -r '.containers[].name' "$DOCKER_STATE_FILE" | sort | tr '\n' ' ')
    [ "$names" = "app-one app-two " ]
}

@test "a container stopped before the backup is never captured (DOCK-03 basis)" {
    stub_container c1 app-running 1
    stub_container c2 app-already-stopped 0

    run_stop_module

    captured=$(jq -r '.containers[].name' "$DOCKER_STATE_FILE")
    [[ "$captured" == *"app-running"* ]]
    [[ "$captured" != *"app-already-stopped"* ]]
}

@test "capture state records run id and run dir for ExecStopPost" {
    stub_container c1 app-one 1

    run_stop_module

    run_id=$(jq -r '.run_id' "$DOCKER_STATE_FILE")
    run_dir=$(jq -r '.run_dir' "$DOCKER_STATE_FILE")
    [ "$run_id" = "docker-stop-test" ]
    [ "$run_dir" = "$BACKUP_RUN_DIR" ]
}

@test "a durable copy of the capture is written into the run directory" {
    stub_container c1 app-one 1

    run_stop_module

    [ -f "${BACKUP_RUN_DIR}/docker-captured.json" ]
    jq -e '.containers | length == 1' "${BACKUP_RUN_DIR}/docker-captured.json"
}

@test "clean stop of every container yields SUCCESS" {
    stub_container c1 app-one 1
    stub_container c2 app-two 1

    run_stop_module

    status=$(state_get '.modules["docker-stop"].status')
    [ "$status" = "SUCCESS" ]
    ! stub_is_running c1
    ! stub_is_running c2
}

@test "no running containers yields SUCCESS with DOCKER_NO_CONTAINERS_RUNNING" {
    run_stop_module

    status=$(state_get '.modules["docker-stop"].status')
    reason=$(state_get '.modules["docker-stop"].reason_code')
    [ "$status" = "SUCCESS" ]
    [ "$reason" = "DOCKER_NO_CONTAINERS_RUNNING" ]
}

@test "unreachable daemon yields WARNING and does not block the pipeline" {
    export DOCKER_STUB_DAEMON_DOWN=1

    run_stop_module

    status=$(state_get '.modules["docker-stop"].status')
    reason=$(state_get '.modules["docker-stop"].reason_code')
    [ "$status" = "WARNING" ]
    [ "$reason" = "DOCKER_DAEMON_UNAVAILABLE" ]
}

@test "a container that ignores stop is killed and reported as WARNING" {
    stub_container c1 stubborn 1 refuse_stop
    stub_container c2 polite 1

    run_stop_module

    status=$(state_get '.modules["docker-stop"].status')
    reason=$(state_get '.modules["docker-stop"].reason_code')
    [ "$status" = "WARNING" ]
    [ "$reason" = "DOCKER_STOP_ESCALATED_TO_KILL" ]

    # Both are down, and the offender is named in issues[].
    ! stub_is_running c1
    ! stub_is_running c2
    issue=$(state_get '.modules["docker-stop"].issues[0].context')
    [ "$issue" = "stubborn" ]
}

@test "kill is escalated only to the container that needed it" {
    stub_container c1 stubborn 1 refuse_stop
    stub_container c2 polite 1

    run_stop_module

    # Exactly one kill call, for the stubborn container only.
    [ "$(stub_call_count kill)" -eq 1 ]
    grep -q '^kill c1$' "$DOCKER_STUB_LOG"
}

@test "a container surviving kill is WARNING, not FAILED, so the snapshot proceeds (D-44)" {
    stub_container c1 unkillable 1 refuse_stop_and_kill
    stub_container c2 polite 1

    run_stop_module

    status=$(state_get '.modules["docker-stop"].status')
    reason=$(state_get '.modules["docker-stop"].reason_code')
    [ "$status" = "WARNING" ]
    [ "$reason" = "DOCKER_STOP_STILL_RUNNING" ]
}

@test "a WARNING stop still satisfies the snapshot dependency (D-44 end to end)" {
    register_module docker-stop --script "${REPO_ROOT}/modules/docker-stop.sh"
    register_module snapshot --depends docker-stop --script "${FIXTURES_DIR}/succeed.sh"

    stub_container c1 unkillable 1 refuse_stop_and_kill

    run_pipeline_modules

    stop_status=$(state_get '.modules["docker-stop"].status')
    snap_status=$(state_get '.modules["snapshot"].status')
    [ "$stop_status" = "WARNING" ]
    [ "$snap_status" = "SUCCESS" ]
}

@test "still-running and killed containers are both named in issues[]" {
    stub_container c1 unkillable 1 refuse_stop_and_kill
    stub_container c2 stubborn 1 refuse_stop

    run_stop_module

    codes=$(state_get '.modules["docker-stop"].issues[].code' | sort -u | tr '\n' ' ')
    [[ "$codes" == *"DOCKER_STOP_ESCALATED_TO_KILL"* ]]
    [[ "$codes" == *"DOCKER_STOP_STILL_RUNNING"* ]]
}

@test "a container that vanishes while stopping is recorded, not fatal" {
    stub_container c1 ghost 1 vanish_after_stop
    stub_container c2 polite 1

    run_stop_module

    status=$(state_get '.modules["docker-stop"].status')
    [ "$status" = "WARNING" ]
    codes=$(state_get '.modules["docker-stop"].issues[].code')
    [[ "$codes" == *"DOCKER_CONTAINER_MISSING"* ]]
}

@test "capture state is written before any container is stopped" {
    # A container that cannot be stopped at all still leaves usable state,
    # which is the property that makes crash recovery possible.
    stub_container c1 unkillable 1 refuse_stop_and_kill

    run_stop_module

    [ -f "$DOCKER_STATE_FILE" ]
    jq -e '.containers | length == 1' "$DOCKER_STATE_FILE"
}
