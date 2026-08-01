#!/usr/bin/env bats
# =============================================================================
# email.bats - REP-02, REP-03: delivery for every outcome, and the retry spool
# =============================================================================

load 'test_helper/common'
load 'test_helper/localflow'
load 'test_helper/mail'

setup() {
    backup_test_setup
    localflow_test_setup
    mail_test_setup
    load_backup_libs
    state_init_run "email-test"
    log_init_run "email-test"
    RESULT="${BACKUP_RUN_DIR}/result.json"
}

teardown() {
    backup_test_teardown
}

# Records module results into the real run state, then runs the email module.
prepare_run() {
    module_register rsync
    module_set_result rsync "${1:-SUCCESS}" 0 "" "snapshot"
    module_register archive
    module_set_result archive "${2:-SUCCESS}" 0 "" "archive"
    module_register cloud-upload
    module_set_result cloud-upload "${3:-SUCCESS}" 0 "" "upload"
    # backup, archive, cloud, docker
    run_set_aggregate "${1:-SUCCESS}" "${2:-SUCCESS}" "${3:-SUCCESS}" "SUCCESS"
}

@test "a successful delivery yields SUCCESS and a report on disk" {
    prepare_run

    run_module email

    [ "$(module_status email)" = "SUCCESS" ]
    [ -f "${BACKUP_RUN_DIR}/report.txt" ]
    [ "$(outbox_count)" -eq 1 ]
}

@test "recipient is loaded from report.conf beside backup.conf" {
    unset EMAIL EMAIL_FROM
    cat > "$(dirname "$BACKUP_CONFIG")/report.conf" <<'EOF'
EMAIL="report-config@example.com"
EMAIL_FROM="backup-report@example.com"
EOF
    prepare_run

    run_module email

    [ "$(module_status email)" = "SUCCESS" ]
    msg=$(outbox_latest)
    grep -q '^To: report-config@example.com' "$msg"
    grep -q '^From: backup-report@example.com' "$msg"
}

@test "the delivered message carries the computed subject and the report body" {
    prepare_run

    run_module email

    msg=$(outbox_latest)
    grep -q '^To: ops@example.com' "$msg"
    grep -q '^Subject: \[OK\] Backup' "$msg"
    grep -q 'RELATORIO DE BACKUP' "$msg"
}

@test "a copy is written to REPORT_DIR with a latest pointer" {
    prepare_run

    run_module email

    [ -n "$(find "$REPORT_DIR" -name 'backup_report_*.txt' -print -quit)" ]
    [ -L "${REPORT_DIR}/latest.txt" ]
}

@test "two runs on the same day do not overwrite each other" {
    # V2 wrote backup_report_YYYYMMDD.txt, so a second run replaced the first.
    prepare_run
    run_module email

    state_init_run "email-test-second"
    log_init_run "email-test-second"
    RESULT="${BACKUP_RUN_DIR}/result.json"
    prepare_run
    run_module email

    count=$(find "$REPORT_DIR" -name 'backup_report_*.txt' | wc -l)
    [ "$count" -eq 2 ]
}

@test "an SMTP failure spools the report and reports WARNING" {
    export STUB_MSMTP_FAIL=1
    prepare_run

    run_module email

    [ "$(module_status email)" = "WARNING" ]
    [ "$(module_reason email)" = "EMAIL_SPOOLED" ]
    [ "$(spool_count)" -eq 1 ]
}

@test "the spool entry is self-contained: subject, recipient and body" {
    export STUB_MSMTP_FAIL=1
    prepare_run

    run_module email

    entry=$(spool_latest)
    grep -q '^X-Spool-Subject: \[OK\] Backup' "$entry"
    grep -q '^X-Spool-Recipient: ops@example.com' "$entry"
    grep -q 'RELATORIO DE BACKUP' "$entry"
}

@test "msmtp missing spools rather than losing the report" {
    # The stub directory has to leave $PATH entirely, otherwise msmtp is still
    # found there behind the trimmed copy.
    reduced=$(localflow_path_without msmtp)
    prepare_run

    PATH="$reduced" run_module email

    [ "$(module_status email)" = "WARNING" ]
    [ "$(spool_count)" -eq 1 ]
}

@test "no recipient configured is a clear failure, and nothing is spooled" {
    export EMAIL=""
    prepare_run

    run_module email

    [ "$(module_status email)" = "FAILED" ]
    [ "$(module_reason email)" = "EMAIL_NO_RECIPIENT" ]
    [ "$(spool_count)" -eq 0 ]
}

@test "the report is sent even when every other module failed (REP-02)" {
    prepare_run FAILED FAILED FAILED

    run_module email

    [ "$(module_status email)" = "SUCCESS" ]
    [ "$(outbox_count)" -eq 1 ]
    msg=$(outbox_latest)
    grep -q '^Subject: \[ERROR\]' "$msg"
}

@test "the report is sent when modules were skipped (REP-02)" {
    module_register rsync
    module_set_result rsync FAILED 1 RSYNC_EXIT_NONZERO "failed"
    module_register archive
    module_set_skipped archive DEPENDENCY_FAILED "dependency 'rsync' did not reach SUCCESS/WARNING"
    run_set_aggregate FAILED SUCCESS SUCCESS SUCCESS

    run_module email

    [ "$(module_status email)" = "SUCCESS" ]
    msg=$(outbox_latest)
    grep -q 'Modulos pulados' "$msg"
}

@test "email failure does not affect the backup dimension" {
    export STUB_MSMTP_FAIL=1
    prepare_run
    register_module email --finalizer --dimension none --script "${REPO_ROOT}/modules/email.sh"
    run_single_module email

    # Whether the mail got out says nothing about the backup being usable.
    [ "$(compute_dimension_aggregate backup)" = "SUCCESS" ]
    [ "$(compute_dimension_aggregate none)" = "WARNING" ]
}

@test "missing run state is a clear failure" {
    # Run the module directly: registering it through the runner would itself
    # need the state file this test is removing.
    export BACKUP_RUN_DIR="${TEST_TMP_DIR}/no-state"
    mkdir -p "$BACKUP_RUN_DIR"

    run_module_direct email

    [ "$status" -eq 1 ]
    [ "$(cat "$MODULE_REASON_FILE")" = "REPORT_STATE_MISSING" ]
}

@test "an acknowledged condition produces an OK subject with the warning in the body" {
    export REPORT_ACKNOWLEDGED_CODES="SMART_DEVICE_ALERT"
    module_register smart
    module_set_result smart WARNING 2 SMART_DEVICE_ALERT "disk alerts" \
        '[{"code":"SMART_DEVICE_ALERT","context":"/dev/sda pending=200"}]'
    run_set_aggregate SUCCESS SUCCESS SUCCESS SUCCESS

    # smart belongs to no dimension, which is exactly why suppressed findings
    # must be collected across all modules rather than per dimension.
    run_module email

    msg=$(outbox_latest)
    grep -q '^Subject: \[OK\]' "$msg"
    grep -q '/dev/sda pending=200' "$msg"
    grep -q 'CONDICOES CONHECIDAS' "$msg"
}

# -----------------------------------------------------------------------------
# Spool retry
# -----------------------------------------------------------------------------

@test "flush-spool delivers a pending entry and removes it" {
    source "${REPO_ROOT}/lib/notify.sh"
    printf 'body text\n' > "${TEST_TMP_DIR}/body.txt"
    STUB_MSMTP_FAIL=1 notify_send_or_spool "[WARN] test" "${TEST_TMP_DIR}/body.txt" "r1" || true
    [ "$(spool_count)" -eq 1 ]

    run notify_flush_spool

    [ "$status" -eq 0 ]
    [[ "$output" == *"sent=1"* ]]
    [ "$(spool_count)" -eq 0 ]
    [ "$(outbox_count)" -eq 1 ]
}

@test "flush-spool sends oldest first" {
    source "${REPO_ROOT}/lib/notify.sh"
    printf 'first\n' > "${TEST_TMP_DIR}/b1.txt"
    printf 'second\n' > "${TEST_TMP_DIR}/b2.txt"
    STUB_MSMTP_FAIL=1 notify_spool "[WARN] first" "${TEST_TMP_DIR}/b1.txt" "r1" >/dev/null
    sleep 1
    STUB_MSMTP_FAIL=1 notify_spool "[WARN] second" "${TEST_TMP_DIR}/b2.txt" "r2" >/dev/null
    touch -d '2 hours ago' "$(find "$SPOOL_DIR" -name '*r1.mail')"

    notify_flush_spool

    # Both delivered, and the older one first.
    [ "$(outbox_count)" -eq 2 ]
    oldest=$(find "$STUB_MSMTP_OUTBOX" -type f -printf '%T@ %p\n' | sort -n | head -1 | cut -d' ' -f2-)
    grep -q 'first' "$oldest"
}

@test "a spool entry older than the limit is discarded with a notice" {
    source "${REPO_ROOT}/lib/notify.sh"
    export SPOOL_RETRY_MAX_AGE_HOURS=1
    # The filename carries the epoch, which is what the age check reads.
    old_epoch=$(( $(date +%s) - 7200 ))
    printf 'X-Spool-Subject: [WARN] stale\nX-Spool-Recipient: ops@example.com\n\nold body\n' \
        > "${SPOOL_DIR}/${old_epoch}-stale.mail"

    run notify_flush_spool

    [[ "$output" == *"expired=1"* ]]
    [ "$(spool_count)" -eq 0 ]
    [ "$(outbox_count)" -eq 0 ]
}

@test "an entry that still cannot be delivered stays pending" {
    source "${REPO_ROOT}/lib/notify.sh"
    printf 'body\n' > "${TEST_TMP_DIR}/b.txt"
    STUB_MSMTP_FAIL=1 notify_spool "[WARN] keep" "${TEST_TMP_DIR}/b.txt" "r1" >/dev/null

    STUB_MSMTP_FAIL=1 run notify_flush_spool

    [[ "$output" == *"pending=1"* ]]
    [ "$(spool_count)" -eq 1 ]
}

@test "flushing an empty spool is a successful no-op" {
    source "${REPO_ROOT}/lib/notify.sh"

    run notify_flush_spool

    [ "$status" -eq 0 ]
    [[ "$output" == *"sent=0"* ]]
}
