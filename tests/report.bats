#!/usr/bin/env bats
# =============================================================================
# report.bats - REP-01: the report is rendered from state, not from logs
# =============================================================================

load 'test_helper/common'
load 'test_helper/localflow'
load 'test_helper/mail'

setup() {
    backup_test_setup
    localflow_test_setup
    mail_test_setup
    source "${REPO_ROOT}/lib/severity.sh"
    source "${REPO_ROOT}/lib/report.sh"
    RESULT="${TEST_TMP_DIR}/result.json"
    make_result
}

teardown() {
    backup_test_teardown
}

@test "the report renders with no log files present at all" {
    # REP-01: nothing is inferred from logs, so an empty log directory is fine.
    rm -rf "${BACKUP_LOG_DIR:?}"/*
    result_module rsync SUCCESS ""

    run report_render "$RESULT"

    [ "$status" -eq 0 ]
    [[ "$output" == *"RELATORIO DE BACKUP"* ]]
    [[ "$output" == *"20260726T063000+0000"* ]]
}

@test "all four dimensions appear in the summary" {
    make_result SUCCESS SUCCESS FAILED SUCCESS

    run report_render "$RESULT"

    [[ "$output" == *"Backup local"* ]]
    [[ "$output" == *"Arquivo (TAR)"* ]]
    [[ "$output" == *"Destino rclone"* ]]
    [[ "$output" == *"Containers"* ]]
}

@test "the module table lists every module with its status and reason" {
    result_module rsync WARNING RSYNC_PARTIAL_TRANSFER
    result_module archive SUCCESS ""

    run report_render "$RESULT"

    [[ "$output" == *"rsync"* ]]
    [[ "$output" == *"RSYNC_PARTIAL_TRANSFER"* ]]
    [[ "$output" == *"archive"* ]]
}

@test "a skipped module states which dependency caused it" {
    result_module archive SKIPPED DEPENDENCY_FAILED \
        '{"summary":"Skipped: dependency '"'"'rsync'"'"' did not reach SUCCESS/WARNING"}'

    run report_render "$RESULT"

    [[ "$output" == *"Modulos pulados"* ]]
    [[ "$output" == *"rsync"* ]]
}

@test "failed containers appear by name, not as a count" {
    result_module docker-restore FAILED DOCKER_RESTORE_INCOMPLETE
    result_issue docker-restore DOCKER_CONTAINER_EXITED_AFTER_START "chatwoot-postgres-1"

    run report_render "$RESULT"

    [[ "$output" == *"chatwoot-postgres-1"* ]]
}

@test "rsync statistics are printed as recorded, not re-derived" {
    result_module rsync SUCCESS "" \
        '{"exit_code":0,"metrics":{"files_total":"1234","files_transferred":"45","bytes_sent":"52430000"}}'

    run report_render "$RESULT"

    [[ "$output" == *"1234"* ]]
    [[ "$output" == *"45"* ]]
    [[ "$output" == *"52430000"* ]]
}

@test "the archive size and checksum are printed" {
    result_module archive SUCCESS "" \
        '{"metrics":{"archive_name":"backup_srv_2026-07-26T06-40-00.tar.gz","size_bytes":"1073741824","sha256":"abc123"}}'

    run report_render "$RESULT"

    [[ "$output" == *"backup_srv_2026-07-26T06-40-00.tar.gz"* ]]
    [[ "$output" == *"1073741824"* ]]
    [[ "$output" == *"abc123"* ]]
}

@test "a failed upload is never described as an offsite copy" {
    # The 11 July defect: the report claimed TAR OK while the upload had failed.
    make_result SUCCESS SUCCESS FAILED SUCCESS
    result_module archive SUCCESS "" '{"metrics":{"archive_name":"backup.tar.gz"}}'
    result_module cloud-upload FAILED CLOUD_UPLOAD_FAILED

    run report_render "$RESULT"

    [[ "$output" == *"nao existe copia verificada no destino rclone"* ]]
}

@test "a verified upload is stated explicitly" {
    result_module cloud-upload SUCCESS "" \
        '{"metrics":{"remote_path":"remote:SERVER-BACKUP/backup.tar.gz","remote_size_bytes":"100"}}'

    run report_render "$RESULT"

    [[ "$output" == *"verificado no destino e promovido"* ]]
}

@test "SMART findings appear per device with their values" {
    result_module smart WARNING SMART_DEVICE_ALERT
    result_issue smart SMART_DEVICE_ALERT "/dev/sda pending=200 offline_uncorrectable=200"

    run report_render "$RESULT"

    [[ "$output" == *"/dev/sda"* ]]
    [[ "$output" == *"pending=200"* ]]
}

@test "fsck findings appear separately from other storage issues" {
    result_module storage WARNING STORAGE_FSCK_UNCORRECTED
    result_issue storage STORAGE_FSCK_UNCORRECTED "storage1 (/dev/sdb1)"

    run report_render "$RESULT"

    [[ "$output" == *"fsck"* ]]
    [[ "$output" == *"storage1"* ]]
}

@test "an acknowledged finding is still printed in the body (D-99)" {
    # The boundary: acknowledgement may quieten the subject, never the report.
    make_result WARNING SUCCESS SUCCESS SUCCESS
    result_module smart WARNING SMART_DEVICE_ALERT
    result_issue smart SMART_DEVICE_ALERT "/dev/sda pending=200"
    result_module storage WARNING STORAGE_FSCK_UNCORRECTED
    result_issue storage STORAGE_FSCK_UNCORRECTED "storage1"
    REPORT_ACKNOWLEDGED_CODES="STORAGE_FSCK_UNCORRECTED"

    run report_render "$RESULT"

    # The raw status is still WARNING in the summary...
    [[ "$output" == *"Backup local"*"WARNING"* ]]
    # ...the finding itself is still there...
    [[ "$output" == *"storage1"* ]]
    # ...and the downgrade is declared rather than silent.
    [[ "$output" == *"CONDICOES CONHECIDAS"* ]]
    [[ "$output" == *"severidade foi reduzida"* ]]
}

@test "no downgrade notice appears when nothing was suppressed" {
    result_module rsync SUCCESS ""

    run report_render "$RESULT"

    [[ "$output" != *"CONDICOES CONHECIDAS"* ]]
    [[ "$output" != *"severidade foi reduzida"* ]]
}

@test "artifacts are listed with their paths" {
    result_module archive SUCCESS "" \
        '{"artifacts":[{"kind":"archive","path":"/storage2/DATA/backup.tar.gz"}]}'

    run report_render "$RESULT"

    [[ "$output" == *"/storage2/DATA/backup.tar.gz"* ]]
}

@test "the run duration is computed from the recorded timestamps" {
    run report_render "$RESULT"

    # 06:30 to 07:12 is 42 minutes.
    [[ "$output" == *"42min"* ]]
}

@test "report_write produces a file on disk" {
    out="${TEST_TMP_DIR}/report.txt"

    report_write "$RESULT" "$out"

    [ -f "$out" ]
    grep -q "RELATORIO DE BACKUP" "$out"
}

@test "report_write fails cleanly when there is no state file" {
    run report_write "${TEST_TMP_DIR}/missing.json" "${TEST_TMP_DIR}/out.txt"
    [ "$status" -ne 0 ]
}
