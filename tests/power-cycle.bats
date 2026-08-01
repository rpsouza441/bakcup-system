#!/usr/bin/env bats

load 'test_helper/common'
load 'test_helper/deployment'

setup() {
    backup_test_setup
    deployment_test_setup
}

teardown() {
    backup_test_teardown
}

@test "check validates no/off modes and shows the alarm" {
    run "${REPO_ROOT}/bin/power-cycle" check
    [ "$status" -eq 0 ]
    [[ "$output" == *POWER_CYCLE_CHECK_OK* ]]
    grep -q 'rtcwake --list-modes' "$STUB_CALL_LOG"
    grep -q 'rtcwake -m show' "$STUB_CALL_LOG"
}

@test "show only displays the alarm" {
    run "${REPO_ROOT}/bin/power-cycle" show
    [ "$status" -eq 0 ]
    grep -q 'rtcwake -m show' "$STUB_CALL_LOG"
    ! grep -q 'rtcwake -m off' "$STUB_CALL_LOG"
}

@test "test uses alarm-only mode no" {
    run "${REPO_ROOT}/bin/power-cycle" test --seconds 300
    [ "$status" -eq 0 ]
    grep -q 'rtcwake -m no -s 300' "$STUB_CALL_LOG"
    ! grep -q '^sync ' "$STUB_CALL_LOG"
}

@test "only explicit run syncs then uses off mode" {
    run "${REPO_ROOT}/bin/power-cycle" run --seconds 300
    [ "$status" -eq 0 ]
    sync_line="$(grep -n '^sync ' "$STUB_CALL_LOG" | cut -d: -f1)"
    off_line="$(grep -n 'rtcwake -m off -s 300' "$STUB_CALL_LOG" | cut -d: -f1)"
    [ "$sync_line" -lt "$off_line" ]
}

@test "dry-run never syncs or sets an alarm" {
    run "${REPO_ROOT}/bin/power-cycle" run --seconds 300 --dry-run
    [ "$status" -eq 0 ]
    ! grep -q '^sync ' "$STUB_CALL_LOG"
    ! grep -Eq 'rtcwake -m (off|no)' "$STUB_CALL_LOG"
}

@test "interval must be an integer inside safe bounds" {
    for invalid in abc 299 86401; do
        : > "$STUB_CALL_LOG"
        run "${REPO_ROOT}/bin/power-cycle" run --seconds "$invalid"
        [ "$status" -ne 0 ]
        ! grep -q '^sync ' "$STUB_CALL_LOG"
        ! grep -q 'rtcwake -m off' "$STUB_CALL_LOG"
    done
}

@test "missing rtcwake is refused" {
    export RTCWAKE_BIN="${TEST_TMP_DIR}/missing-rtcwake"
    run "${REPO_ROOT}/bin/power-cycle" run --seconds 300
    [ "$status" -ne 0 ]
    [[ "$output" == *POWER_CYCLE_RTCWAKE_MISSING* ]]
}

@test "unsupported off mode is refused before sync" {
    export STUB_RTCWAKE_MODES="no show"
    run "${REPO_ROOT}/bin/power-cycle" run --seconds 300
    [ "$status" -ne 0 ]
    [[ "$output" == *POWER_CYCLE_MODE_UNSUPPORTED* ]]
    ! grep -q '^sync ' "$STUB_CALL_LOG"
}

@test "held backup lock refuses poweroff" {
    mkdir -p "$BACKUP_RUNTIME_DIR"
    exec 8>"$BACKUP_RUNTIME_DIR/backup.lock"
    flock -n 8
    : > "$STUB_CALL_LOG"
    run "${REPO_ROOT}/bin/power-cycle" run --seconds 300
    [ "$status" -ne 0 ]
    [[ "$output" == *POWER_CYCLE_BACKUP_ACTIVE* ]]
    ! grep -q '^sync ' "$STUB_CALL_LOG"
    ! grep -q 'rtcwake -m off' "$STUB_CALL_LOG"
}

@test "pending Docker recovery refuses poweroff" {
    mkdir -p "$BACKUP_RUNTIME_DIR"
    printf 'container-id\n' > "$BACKUP_RUNTIME_DIR/docker-running.list"
    : > "$STUB_CALL_LOG"
    run "${REPO_ROOT}/bin/power-cycle" run --seconds 300
    [ "$status" -ne 0 ]
    [[ "$output" == *POWER_CYCLE_DOCKER_RECOVERY_PENDING* ]]
    ! grep -q '^sync ' "$STUB_CALL_LOG"
    ! grep -q 'rtcwake -m off' "$STUB_CALL_LOG"
}
