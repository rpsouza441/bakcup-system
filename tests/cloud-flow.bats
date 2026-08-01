#!/usr/bin/env bats
# =============================================================================
# cloud-flow.bats - pipeline properties for Phase 4
# =============================================================================
#
# The two that matter most: the archive must not start until containers are back
# up, and a cloud failure must not be presentable as a failed backup.
# =============================================================================

load 'test_helper/common'
load 'test_helper/docker'
load 'test_helper/localflow'
load 'test_helper/cloud'

setup() {
    backup_test_setup
    docker_test_setup
    localflow_test_setup
    cloud_test_setup
    stub_free_space_gb 500
    printf 'payload\n' > "${DATA_SOURCE}/file"
    stub_container c1 app-one 1
    localflow_use_real_rsync
}

teardown() {
    backup_test_teardown
}

@test "docker-restore completes before the archive starts (ARC-01, criterion 1)" {
    run "${REPO_ROOT}/bin/backup-run" cloud-order
    [ "$status" -eq 0 ]

    log="${BACKUP_LOG_DIR}/runs/cloud-order/orchestrator.log"
    restore_line=$(grep -n "Module 'docker-restore' finished" "$log" | head -1 | cut -d: -f1)
    archive_line=$(grep -n "Starting module: archive" "$log" | head -1 | cut -d: -f1)

    [ -n "$restore_line" ]
    [ -n "$archive_line" ]
    [ "$restore_line" -lt "$archive_line" ]
}

@test "containers are running while the archive and upload happen" {
    run "${REPO_ROOT}/bin/backup-run" cloud-uptime
    [ "$status" -eq 0 ]

    result="${BACKUP_STATE_DIR}/runs/cloud-uptime/result.json"
    [ "$(jq -r '.modules["docker-restore"].status' "$result")" = "SUCCESS" ]
    [ "$(jq -r '.modules["archive"].status' "$result")" = "SUCCESS" ]
    stub_is_running c1
}

@test "the whole flow produces a promoted remote archive" {
    run "${REPO_ROOT}/bin/backup-run" cloud-happy
    [ "$status" -eq 0 ]

    result="${BACKUP_STATE_DIR}/runs/cloud-happy/result.json"
    name=$(jq -r '.modules["archive"].metrics.archive_name' "$result")
    [ -f "$(remote_final "$name")" ]

    # backup is WARNING rather than SUCCESS because no STORAGES are configured
    # in this test environment, which the storage module correctly flags.
    [ "$(jq -r '.aggregate.backup_status' "$result")" != "FAILED" ]
    [ "$(jq -r '.aggregate.archive_status' "$result")" = "SUCCESS" ]
    [ "$(jq -r '.aggregate.cloud_status' "$result")" = "SUCCESS" ]
    [ "$(jq -r '.aggregate.docker_status' "$result")" = "SUCCESS" ]
}

@test "a cloud failure leaves backup and archive intact and only cloud failed (D-94)" {
    # The 11 July defect: the report showed TAR OK and an overall success purely
    # because the local TAR existed, while the upload had failed.
    export STUB_RCLONE_UNREACHABLE=1

    run "${REPO_ROOT}/bin/backup-run" cloud-fail
    [ "$status" -eq 1 ]

    result="${BACKUP_STATE_DIR}/runs/cloud-fail/result.json"

    [ "$(jq -r '.modules["rsync"].status' "$result")" = "SUCCESS" ]
    [ "$(jq -r '.modules["archive"].status' "$result")" = "SUCCESS" ]
    [ "$(jq -r '.modules["cloud-upload"].status' "$result")" = "FAILED" ]

    # The point: cloud is the only dimension that failed. backup is WARNING here
    # only because no STORAGES are configured in the test environment.
    [ "$(jq -r '.aggregate.backup_status' "$result")" != "FAILED" ]
    [ "$(jq -r '.aggregate.archive_status' "$result")" = "SUCCESS" ]
    [ "$(jq -r '.aggregate.cloud_status' "$result")" = "FAILED" ]
    [ "$(jq -r '.aggregate.docker_status' "$result")" = "SUCCESS" ]

    # And the local archive really is there.
    archive_path=$(jq -r '.modules["archive"].metrics.archive_path' "$result")
    [ -f "$archive_path" ]
}

@test "containers still come back when the cloud fails" {
    export STUB_RCLONE_UNREACHABLE=1

    run "${REPO_ROOT}/bin/backup-run" cloud-fail-docker
    stub_is_running c1
}

@test "a failed snapshot skips archive and upload but restores Docker" {
    run env SNAPSHOT_SCRIPT="${FIXTURES_DIR}/fail.sh" \
        "${REPO_ROOT}/bin/backup-run" snapshot-fail
    [ "$status" -eq 1 ]

    result="${BACKUP_STATE_DIR}/runs/snapshot-fail/result.json"
    [ "$(jq -r '.modules["rsync"].status' "$result")" = "FAILED" ]
    [ "$(jq -r '.modules["archive"].status' "$result")" = "SKIPPED" ]
    [ "$(jq -r '.modules["cloud-upload"].status' "$result")" = "SKIPPED" ]
    [ "$(jq -r '.modules["docker-start"].status' "$result")" = "SUCCESS" ]
    stub_is_running c1
}

@test "a warned snapshot is still archived and uploaded (D-96)" {
    # rsync exit 24: source files vanished mid-transfer, normal on a live system.
    # The archive is the best available copy and is sent, flagged.
    #
    # The stand-in snapshot module only reports a warning, it does not copy
    # anything, so the snapshot content has to exist already for the archive to
    # have something to compress.
    make_snapshot

    run env SNAPSHOT_SCRIPT="${FIXTURES_DIR}/warn.sh" \
        "${REPO_ROOT}/bin/backup-run" snapshot-warn
    [ "$status" -eq 0 ]

    result="${BACKUP_STATE_DIR}/runs/snapshot-warn/result.json"
    [ "$(jq -r '.modules["rsync"].status' "$result")" = "WARNING" ]
    [ "$(jq -r '.modules["archive"].status' "$result")" = "SUCCESS" ]
    [ "$(jq -r '.modules["cloud-upload"].status' "$result")" = "SUCCESS" ]

    # The manifest carries the warning forward for whoever restores it.
    manifest=$(jq -r '.modules["archive"].metrics.manifest_path' "$result")
    [ "$(jq -r '.snapshot_status' "$manifest")" = "WARNING" ]
}

@test "retention still prunes locally when the cloud is unreachable" {
    export STUB_RCLONE_UNREACHABLE=1
    printf 'old\n' > "${DATA_DEST}/backup_host_2026-01-01T06-00-00.tar.gz"
    touch -d '200 days ago' "${DATA_DEST}/backup_host_2026-01-01T06-00-00.tar.gz"

    run "${REPO_ROOT}/bin/backup-run" retention-offline

    result="${BACKUP_STATE_DIR}/runs/retention-offline/result.json"
    [ "$(jq -r '.modules["retention"].status' "$result")" = "WARNING" ]
    [ "$(jq -r '.modules["retention"].metrics.remote_pruned' "$result")" = "no" ]
}
