#!/usr/bin/env bats
# =============================================================================
# docker-recover.bats - restore behaviour and idempotency
#                       (DOCK-03, DOCK-04, DOCK-06, criterion 3)
# =============================================================================

load 'test_helper/common'
load 'test_helper/docker'

setup() {
    backup_test_setup
    docker_test_setup
    load_backup_libs
    state_init_run "docker-recover-test"
    log_init_run "docker-recover-test"
}

teardown() {
    backup_test_teardown
}

# Writes a capture state file directly, so restore can be tested in isolation
# from the stop module. Args: id:name pairs.
write_capture() {
    local containers="[]"
    local entry
    for entry in "$@"; do
        containers=$(jq -c --arg id "${entry%%:*}" --arg name "${entry##*:}" \
            '. + [{id: $id, name: $name}]' <<< "$containers")
    done

    mkdir -p "$(dirname "$DOCKER_STATE_FILE")"
    jq -n --arg run_id "docker-recover-test" \
        --arg run_dir "$BACKUP_RUN_DIR" \
        --argjson containers "$containers" \
        '{schema_version: 1, run_id: $run_id, run_dir: $run_dir,
          captured_at: "2026-07-25T00:00:00+00:00", containers: $containers}' \
        > "$DOCKER_STATE_FILE"
}

recover() {
    run "${REPO_ROOT}/bin/docker-recover"
}

@test "no pending state exits 0 (idempotency, success criterion 3)" {
    [ ! -f "$DOCKER_STATE_FILE" ]

    recover

    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing to recover"* ]]
}

@test "an empty capture list exits 0 and clears the state" {
    write_capture

    recover

    [ "$status" -eq 0 ]
    [ ! -f "$DOCKER_STATE_FILE" ]
}

@test "an unreadable state file exits 1 and is left in place for inspection" {
    mkdir -p "$(dirname "$DOCKER_STATE_FILE")"
    echo 'not json at all' > "$DOCKER_STATE_FILE"

    recover

    [ "$status" -eq 1 ]
    [ -f "$DOCKER_STATE_FILE" ]
}

@test "captured containers are started" {
    stub_container c1 app-one 0
    stub_container c2 app-two 0
    write_capture c1:app-one c2:app-two

    recover

    [ "$status" -eq 0 ]
    stub_is_running c1
    stub_is_running c2
}

@test "a container that was NOT captured is left stopped (DOCK-03)" {
    stub_container c1 app-captured 0
    stub_container c2 app-untouched 0
    write_capture c1:app-captured

    recover

    [ "$status" -eq 0 ]
    stub_is_running c1
    ! stub_is_running c2
}

@test "the state file is cleared after a complete recovery" {
    stub_container c1 app-one 0
    write_capture c1:app-one

    recover

    [ ! -f "$DOCKER_STATE_FILE" ]
}

@test "running it twice is harmless and starts nothing the second time" {
    stub_container c1 app-one 0
    write_capture c1:app-one

    recover
    [ "$status" -eq 0 ]

    : > "$DOCKER_STUB_LOG"
    recover

    [ "$status" -eq 0 ]
    [ "$(stub_call_count start)" -eq 0 ]
}

@test "an already-running captured container is not started again" {
    stub_container c1 app-one 1
    write_capture c1:app-one

    recover

    [ "$status" -eq 0 ]
    [ "$(stub_call_count start)" -eq 0 ]
    stub_is_running c1
}

@test "a container that dies after starting is reported failed, not success" {
    stub_container c1 crashloop 0 die_after_start
    write_capture c1:crashloop

    recover

    [ "$status" -eq 1 ]
    [[ "$output" == *"still not running"* ]]
}

@test "a container still shutting down is not mistaken for one already up" {
    # A container mid-shutdown reports Running=true. Recovery must not dismiss
    # it as healthy and then leave it down, which is what happened for real
    # when systemd stopped a run during the stop phase.
    stub_container c1 shutting-down 1
    write_capture c1:shutting-down

    # Simulate it finishing its shutdown right after the first observation.
    ( sleep 1; printf 'c1 shutting-down 0 normal\n' > "$DOCKER_STUB_STATE" ) &
    helper=$!

    DOCKER_START_SETTLE_SECONDS=2 run "${REPO_ROOT}/bin/docker-recover"
    wait "$helper" 2>/dev/null || true

    [ "$status" -eq 0 ]
    stub_is_running c1
}

@test "a container that dies once succeeds on the retry (dependency timing)" {
    stub_container c1 late-starter 0 die_once
    write_capture c1:late-starter

    recover

    [ "$status" -eq 0 ]
    stub_is_running c1
    [ "$(stub_call_count start)" -ge 2 ]
}

@test "one permanently failing container does not stop the others (DOCK-06)" {
    stub_container c1 broken 0 die_after_start
    stub_container c2 healthy-a 0
    stub_container c3 healthy-b 0
    write_capture c1:broken c2:healthy-a c3:healthy-b

    recover

    [ "$status" -eq 1 ]
    stub_is_running c2
    stub_is_running c3
}

@test "incomplete recovery keeps the state file so a later attempt can retry" {
    stub_container c1 broken 0 die_after_start
    write_capture c1:broken

    recover

    [ "$status" -eq 1 ]
    [ -f "$DOCKER_STATE_FILE" ]
}

@test "a vanished container is recorded and does not block the rest" {
    stub_container c2 survivor 0
    write_capture c1:gone-container c2:survivor

    recover

    [ "$status" -eq 0 ]
    stub_is_running c2
    [[ "$output" == *"no longer exists"* ]]
}

@test "a failing docker start is reported as a failure" {
    stub_container c1 wont-start 0 fail_start
    write_capture c1:wont-start

    recover

    [ "$status" -eq 1 ]
}

@test "unreachable daemon during recovery fails without clearing the state" {
    stub_container c1 app-one 0
    write_capture c1:app-one
    export DOCKER_STUB_DAEMON_DOWN=1

    recover

    [ "$status" -eq 1 ]
    [ -f "$DOCKER_STATE_FILE" ]
}

@test "standalone recovery writes its outcome into result.json (ExecStopPost path)" {
    stub_container c1 app-one 0
    write_capture c1:app-one

    # No MODULE_* variables set: this is the systemd invocation shape.
    recover
    [ "$status" -eq 0 ]

    docker_status=$(state_get '.modules["docker-start"].status')
    [ "$docker_status" = "SUCCESS" ]
}

@test "standalone recovery records per-container failures in result.json" {
    stub_container c1 broken 0 die_after_start
    write_capture c1:broken

    recover
    [ "$status" -eq 1 ]

    docker_status=$(state_get '.modules["docker-start"].status')
    reason=$(state_get '.modules["docker-start"].reason_code')
    context=$(state_get '.modules["docker-start"].issues[0].context')
    [ "$docker_status" = "FAILED" ]
    [ "$reason" = "DOCKER_RESTORE_INCOMPLETE" ]
    [ "$context" = "broken" ]
}

@test "--state selects an alternative capture file" {
    stub_container c1 app-one 0
    alt="${TEST_TMP_DIR}/alt-capture.json"
    DOCKER_STATE_FILE="$alt" write_capture c1:app-one
    [ -f "$alt" ]

    run "${REPO_ROOT}/bin/docker-recover" --state "$alt"

    [ "$status" -eq 0 ]
    stub_is_running c1
    [ ! -f "$alt" ]
}
