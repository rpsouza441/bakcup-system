#!/usr/bin/env bats
# =============================================================================
# backupctl.bats - SCH-02: applying a schedule safely
# =============================================================================

load 'test_helper/common'
load 'test_helper/localflow'
load 'test_helper/mail'

setup() {
    backup_test_setup
    localflow_test_setup
    mail_test_setup
    load_backup_libs
    export DROPIN_DIR="${TEST_TMP_DIR}/timer.d"
}

teardown() {
    backup_test_teardown
}

set_calendar() {
    printf 'DATA_SOURCE="%s"\nDATA_DEST="%s"\nSTORAGES=()\nBACKUP_ON_CALENDAR="%s"\n' \
        "$DATA_SOURCE" "$DATA_DEST" "$1" > "$BACKUP_CONFIG"
}

@test "a valid calendar expression is applied as a drop-in" {
    set_calendar "*-*-* 06:30:00"

    run "${REPO_ROOT}/bin/backupctl" apply-config

    [ "$status" -eq 0 ]
    [[ "$output" == *"SCHEDULE_APPLIED"* ]]
    [ -f "${DROPIN_DIR}/schedule.conf" ]
    grep -q 'OnCalendar=\*-\*-\* 06:30:00' "${DROPIN_DIR}/schedule.conf"
}

@test "an invalid expression is refused and NO drop-in is written" {
    # A drop-in that does not parse leaves a timer that never fires, which looks
    # exactly like a working one until a backup is actually needed.
    set_calendar "every second tuesday at teatime"

    run "${REPO_ROOT}/bin/backupctl" apply-config

    [ "$status" -ne 0 ]
    [[ "$output" == *"SCHEDULE_INVALID_CALENDAR"* ]]
    [ ! -f "${DROPIN_DIR}/schedule.conf" ]
}

@test "an existing drop-in is not damaged by a failed apply" {
    set_calendar "*-*-* 06:30:00"
    "${REPO_ROOT}/bin/backupctl" apply-config >/dev/null
    grep -q '06:30:00' "${DROPIN_DIR}/schedule.conf"

    set_calendar "nonsense value"
    run "${REPO_ROOT}/bin/backupctl" apply-config

    [ "$status" -ne 0 ]
    # The previous, working schedule survives.
    grep -q '06:30:00' "${DROPIN_DIR}/schedule.conf"
}

@test "the drop-in resets OnCalendar before setting it" {
    # Without the empty assignment systemd accumulates the unit's default and
    # the drop-in, producing two runs a day.
    set_calendar "*-*-* 03:00:00"

    "${REPO_ROOT}/bin/backupctl" apply-config >/dev/null

    grep -q '^OnCalendar=$' "${DROPIN_DIR}/schedule.conf"
}

@test "only the timer is restarted, never the service" {
    # Restarting backup.service would start a backup as a side effect of
    # changing its schedule.
    set_calendar "*-*-* 06:30:00"

    "${REPO_ROOT}/bin/backupctl" apply-config >/dev/null

    grep -q 'systemctl restart backup.timer' "$STUB_CALL_LOG"
    ! grep -q 'systemctl restart backup.service' "$STUB_CALL_LOG"
    ! grep -q 'systemctl start backup.service' "$STUB_CALL_LOG"
}

@test "the schedule is validated before anything is written" {
    set_calendar "*-*-* 06:30:00"

    "${REPO_ROOT}/bin/backupctl" apply-config >/dev/null

    analyze_line=$(grep -n 'systemd-analyze calendar' "$STUB_CALL_LOG" | head -1 | cut -d: -f1)
    reload_line=$(grep -n 'systemctl daemon-reload' "$STUB_CALL_LOG" | head -1 | cut -d: -f1)
    [ -n "$analyze_line" ]
    [ -n "$reload_line" ]
    [ "$analyze_line" -lt "$reload_line" ]
}

@test "an empty BACKUP_ON_CALENDAR falls back to the documented default" {
    # Blank falls back to 06:30 rather than being refused: a host with no
    # schedule at all is worse than one on the default schedule.
    printf 'DATA_SOURCE="%s"\nDATA_DEST="%s"\nSTORAGES=()\nBACKUP_ON_CALENDAR=""\n' \
        "$DATA_SOURCE" "$DATA_DEST" > "$BACKUP_CONFIG"

    run "${REPO_ROOT}/bin/backupctl" apply-config

    [ "$status" -eq 0 ]
    grep -q 'OnCalendar=\*-\*-\* 06:30:00' "${DROPIN_DIR}/schedule.conf"
}

# -----------------------------------------------------------------------------
# status
# -----------------------------------------------------------------------------

@test "status summarises the last run from state" {
    state_init_run "ctl-status"
    module_register rsync
    module_set_result rsync SUCCESS 0 "" "ok"
    # backup, archive, cloud, docker
    run_set_aggregate SUCCESS SUCCESS FAILED SUCCESS
    run_finish WARNING
    [ "$(state_get '.aggregate.cloud_status')" = "FAILED" ]

    run "${REPO_ROOT}/bin/backupctl" status

    [ "$status" -eq 0 ]
    [[ "$output" == *"ctl-status"* ]]
    [[ "$output" == *"cloud:   FAILED"* ]]
    [[ "$output" == *"rsync: SUCCESS"* ]]
}

@test "status reports acknowledged downgrades" {
    export REPORT_ACKNOWLEDGED_CODES="SMART_DEVICE_ALERT"
    state_init_run "ctl-ack"
    module_register smart
    module_set_result smart WARNING 2 SMART_DEVICE_ALERT "alerts" \
        '[{"code":"SMART_DEVICE_ALERT","context":"/dev/sda"}]'
    run_set_aggregate SUCCESS SUCCESS SUCCESS SUCCESS
    run_finish SUCCESS

    run "${REPO_ROOT}/bin/backupctl" status

    [[ "$output" == *"Severity reduced"* ]]
    [[ "$output" == *"SMART_DEVICE_ALERT"* ]]
}

@test "status without any run is a clear message, not a crash" {
    run "${REPO_ROOT}/bin/backupctl" status

    [ "$status" -ne 0 ]
    [[ "$output" == *"No run state"* ]]
}

@test "status counts undelivered reports" {
    state_init_run "ctl-spool"
    run_set_aggregate SUCCESS SUCCESS SUCCESS SUCCESS
    printf 'X-Spool-Subject: x\n\nbody\n' > "${SPOOL_DIR}/1234-r1.mail"

    run "${REPO_ROOT}/bin/backupctl" status

    [[ "$output" == *"Undelivered reports in the spool: 1"* ]]
}

# -----------------------------------------------------------------------------
# misc
# -----------------------------------------------------------------------------

@test "an unknown command exits non-zero with usage" {
    run "${REPO_ROOT}/bin/backupctl" frobnicate
    [ "$status" -eq 2 ]
    [[ "$output" == *"Usage"* ]]
}

@test "no arguments prints usage without failing" {
    run "${REPO_ROOT}/bin/backupctl"
    [ "$status" -eq 0 ]
    [[ "$output" == *"apply-config"* ]]
}
