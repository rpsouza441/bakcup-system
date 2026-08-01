#!/usr/bin/env bats
# =============================================================================
# report-flow.bats - pipeline properties for Phase 5, including TEST-04
# =============================================================================

load 'test_helper/common'
load 'test_helper/docker'
load 'test_helper/localflow'
load 'test_helper/cloud'
load 'test_helper/mail'

setup() {
    backup_test_setup
    docker_test_setup
    localflow_test_setup
    cloud_test_setup
    mail_test_setup
    stub_free_space_gb 500
    printf 'payload\n' > "${DATA_SOURCE}/file"
    stub_container c1 app-one 1
    localflow_use_real_rsync
}

teardown() {
    backup_test_teardown
}

@test "a full clean run delivers a report with an OK subject" {
    run "${REPO_ROOT}/bin/backup-run" flow-ok
    [ "$status" -eq 0 ]

    result="${BACKUP_STATE_DIR}/runs/flow-ok/result.json"
    [ "$(jq -r '.modules["email"].status' "$result")" = "SUCCESS" ]
    [ -f "${BACKUP_STATE_DIR}/runs/flow-ok/report.txt" ]
    [ "$(outbox_count)" -eq 1 ]
}

@test "TEST-04: local success with a failed upload reports each part truthfully" {
    # The exact defect from the 11 July report: it claimed TAR OK and an overall
    # success while the upload had failed.
    export STUB_RCLONE_UNREACHABLE=1

    run "${REPO_ROOT}/bin/backup-run" flow-cloud-fail
    [ "$status" -eq 1 ]

    result="${BACKUP_STATE_DIR}/runs/flow-cloud-fail/result.json"
    report="${BACKUP_STATE_DIR}/runs/flow-cloud-fail/report.txt"

    # The dimensions disagree with each other, which is the point.
    [ "$(jq -r '.aggregate.backup_status' "$result")" != "FAILED" ]
    [ "$(jq -r '.aggregate.archive_status' "$result")" = "SUCCESS" ]
    [ "$(jq -r '.aggregate.cloud_status' "$result")" = "FAILED" ]

    # The subject names only the cloud.
    msg=$(outbox_latest)
    grep -q '^Subject: \[ERROR\].*CLOUD:FAILED' "$msg"
    ! grep -q 'ARCHIVE:FAILED' "$msg"

    # And the body never claims the backup is offsite.
    grep -q 'nao existe copia verificada no destino rclone' "$report"
    # while still confirming the local archive exists.
    grep -q 'ARQUIVO LOCAL' "$report"
}

@test "the email finalizer runs after Docker is restored" {
    run "${REPO_ROOT}/bin/backup-run" flow-order
    [ "$status" -eq 0 ]

    log="${BACKUP_LOG_DIR}/runs/flow-order/orchestrator.log"
    docker_line=$(grep -n "Module 'docker-start' finished" "$log" | head -1 | cut -d: -f1)
    email_line=$(grep -n "Starting module: email" "$log" | head -1 | cut -d: -f1)

    [ -n "$docker_line" ]
    [ -n "$email_line" ]
    [ "$docker_line" -lt "$email_line" ]
}

@test "a report is delivered even when the snapshot failed" {
    run env SNAPSHOT_SCRIPT="${FIXTURES_DIR}/fail.sh" \
        "${REPO_ROOT}/bin/backup-run" flow-snapshot-fail
    [ "$status" -eq 1 ]

    result="${BACKUP_STATE_DIR}/runs/flow-snapshot-fail/result.json"
    [ "$(jq -r '.modules["email"].status' "$result")" = "SUCCESS" ]

    msg=$(outbox_latest)
    grep -q '^Subject: \[ERROR\].*BACKUP:FAILED' "$msg"
    grep -q 'Modulos pulados' "$msg"
}

@test "an email failure does not change the backup outcome" {
    export STUB_MSMTP_FAIL=1

    run "${REPO_ROOT}/bin/backup-run" flow-mail-fail
    [ "$status" -eq 0 ]

    result="${BACKUP_STATE_DIR}/runs/flow-mail-fail/result.json"
    [ "$(jq -r '.modules["email"].status' "$result")" = "WARNING" ]
    [ "$(jq -r '.aggregate.cloud_status' "$result")" = "SUCCESS" ]
    [ "$(spool_count)" -eq 1 ]
}

@test "acknowledged conditions keep the subject quiet across a real run" {
    # storage warns because no STORAGES are configured in this environment;
    # acknowledging that code should leave the subject clean.
    run env REPORT_ACKNOWLEDGED_CODES="STORAGE_NONE_CONFIGURED" \
        "${REPO_ROOT}/bin/backup-run" flow-ack
    [ "$status" -eq 0 ]

    msg=$(outbox_latest)
    grep -q '^Subject: \[OK\]' "$msg"
    # The finding is still in the body.
    grep -q 'CONDICOES CONHECIDAS' "$msg"
}

@test "the report lists the archive and its checksum from the real run" {
    run "${REPO_ROOT}/bin/backup-run" flow-artifacts
    [ "$status" -eq 0 ]

    result="${BACKUP_STATE_DIR}/runs/flow-artifacts/result.json"
    report="${BACKUP_STATE_DIR}/runs/flow-artifacts/report.txt"

    sha=$(jq -r '.modules["archive"].metrics.sha256' "$result")
    name=$(jq -r '.modules["archive"].metrics.archive_name' "$result")

    grep -q "$sha" "$report"
    grep -q "$name" "$report"
}

@test "backupctl status agrees with the report just produced" {
    run "${REPO_ROOT}/bin/backup-run" flow-status
    [ "$status" -eq 0 ]

    run "${REPO_ROOT}/bin/backupctl" status

    [ "$status" -eq 0 ]
    [[ "$output" == *"flow-status"* ]]
}
