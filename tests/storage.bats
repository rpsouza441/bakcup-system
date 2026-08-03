#!/usr/bin/env bats
# =============================================================================
# storage.bats - LOCAL-01: mounting, fsck classification, destination criticality
# =============================================================================

load 'test_helper/common'
load 'test_helper/localflow'

setup() {
    backup_test_setup
    localflow_test_setup
    load_backup_libs
    state_init_run "storage-test"
    log_init_run "storage-test"

    DEST_MOUNT="${TEST_TMP_DIR}/storage2"
    OTHER_MOUNT="${TEST_TMP_DIR}/storage1"
    export DATA_DEST="${DEST_MOUNT}/DATA"
    mkdir -p "$DEST_MOUNT" "$OTHER_MOUNT"
}

teardown() {
    backup_test_teardown
}

@test "mounting all storages cleanly yields SUCCESS" {
    stub_disk "uuid-dest" "/dev/sdb1" "$DEST_MOUNT" 0
    stub_disk "uuid-other" "/dev/sdc1" "$OTHER_MOUNT" 0
    stub_config_storages \
        "uuid-dest:${DEST_MOUNT}:storage2:1" \
        "uuid-other:${OTHER_MOUNT}:storage1:0"

    run_module storage

    [ "$(module_status storage)" = "SUCCESS" ]
}

@test "an already-mounted storage is left alone" {
    stub_disk "uuid-dest" "/dev/sdb1" "$DEST_MOUNT" 0
    stub_already_mounted "$DEST_MOUNT"
    stub_config_storages "uuid-dest:${DEST_MOUNT}:storage2:1"

    run_module storage

    [ "$(module_status storage)" = "SUCCESS" ]
    # No fsck and no mount call for a disk that was already mounted.
    ! grep -q '^fsck.ext4' "$STUB_CALL_LOG"
}

@test "fsck exit 1 is reported as repaired and the disk still mounts" {
    stub_disk "uuid-dest" "/dev/sdb1" "$DEST_MOUNT" 1
    stub_config_storages "uuid-dest:${DEST_MOUNT}:storage2:1"

    run_module storage

    [ "$(module_status storage)" = "WARNING" ]
    [ "$(module_reason storage)" = "STORAGE_FSCK_REPAIRED" ]
    grep -qxF "$DEST_MOUNT" "$STUB_MOUNTED"
}

@test "fsck exit 2 is reported as reboot-advised and the disk still mounts" {
    stub_disk "uuid-dest" "/dev/sdb1" "$DEST_MOUNT" 2
    stub_config_storages "uuid-dest:${DEST_MOUNT}:storage2:1"

    run_module storage

    [ "$(module_status storage)" = "WARNING" ]
    [ "$(module_reason storage)" = "STORAGE_FSCK_REBOOT_ADVISED" ]
    grep -qxF "$DEST_MOUNT" "$STUB_MOUNTED"
}

@test "fsck exit 4 surfaces uncorrected errors, and the backup still runs" {
    # This is the signal that a disk is failing. It has to reach the report,
    # but it must not by itself stop the backup (D-60).
    stub_disk "uuid-dest" "/dev/sdb1" "$DEST_MOUNT" 4
    stub_config_storages "uuid-dest:${DEST_MOUNT}:storage2:1"

    run_module storage

    [ "$(module_status storage)" = "WARNING" ]
    [ "$(module_reason storage)" = "STORAGE_FSCK_UNCORRECTED" ]
    grep -qxF "$DEST_MOUNT" "$STUB_MOUNTED"
}

@test "fsck operational failure is reported and the disk still mounts" {
    stub_disk "uuid-dest" "/dev/sdb1" "$DEST_MOUNT" 8
    stub_config_storages "uuid-dest:${DEST_MOUNT}:storage2:1"

    run_module storage

    [ "$(module_status storage)" = "WARNING" ]
    [ "$(module_reason storage)" = "STORAGE_FSCK_FAILED" ]
    grep -qxF "$DEST_MOUNT" "$STUB_MOUNTED"
}

@test "the most severe fsck finding becomes the primary reason code" {
    stub_disk "uuid-dest" "/dev/sdb1" "$DEST_MOUNT" 1
    stub_disk "uuid-other" "/dev/sdc1" "$OTHER_MOUNT" 4
    stub_config_storages \
        "uuid-dest:${DEST_MOUNT}:storage2:1" \
        "uuid-other:${OTHER_MOUNT}:storage1:0"

    run_module storage

    [ "$(module_reason storage)" = "STORAGE_FSCK_UNCORRECTED" ]
    codes=$(module_issue_codes storage)
    [[ "$codes" == *"STORAGE_FSCK_REPAIRED"* ]]
    [[ "$codes" == *"STORAGE_FSCK_UNCORRECTED"* ]]
}

@test "a non-destination storage failing is only a WARNING" {
    stub_disk "uuid-dest" "/dev/sdb1" "$DEST_MOUNT" 0
    # uuid-other is never registered with blkid, so it cannot be found.
    stub_config_storages \
        "uuid-dest:${DEST_MOUNT}:storage2:1" \
        "uuid-other:${OTHER_MOUNT}:storage1:0"

    run_module storage

    [ "$(module_status storage)" = "WARNING" ]
    codes=$(module_issue_codes storage)
    [[ "$codes" == *"STORAGE_UUID_NOT_FOUND"* ]]
}

@test "the destination storage failing is FAILED (D-61)" {
    stub_disk "uuid-other" "/dev/sdc1" "$OTHER_MOUNT" 0
    stub_config_storages \
        "uuid-dest:${DEST_MOUNT}:storage2:1" \
        "uuid-other:${OTHER_MOUNT}:storage1:0"

    run_module storage

    [ "$(module_status storage)" = "FAILED" ]
    [ "$(module_reason storage)" = "STORAGE_DEST_UNAVAILABLE" ]
}

@test "a failed mount of the destination is FAILED" {
    stub_disk "uuid-dest" "/dev/sdb1" "$DEST_MOUNT" 0
    export STUB_MOUNT_FAIL_UUIDS="uuid-dest"
    stub_config_storages "uuid-dest:${DEST_MOUNT}:storage2:1"

    run_module storage

    [ "$(module_status storage)" = "FAILED" ]
    codes=$(module_issue_codes storage)
    [[ "$codes" == *"STORAGE_MOUNT_FAILED"* ]]
}

@test "mount success without a verified mountpoint is FAILED" {
    stub_disk "uuid-dest" "/dev/sdb1" "$DEST_MOUNT" 0
    export STUB_MOUNT_NO_RECORD_UUIDS="uuid-dest"
    stub_config_storages "uuid-dest:${DEST_MOUNT}:storage2:1"

    run_module storage

    [ "$(module_status storage)" = "FAILED" ]
    codes=$(module_issue_codes storage)
    [[ "$codes" == *"STORAGE_VERIFY_FAILED"* ]]
}

@test "a device mounted elsewhere never receives fsck" {
    stub_disk "uuid-dest" "/dev/sdb1" "$DEST_MOUNT" 0
    stub_device_mounted_at "/dev/sdb1" "/somewhere-else"
    stub_config_storages "uuid-dest:${DEST_MOUNT}:storage2:1"

    run_module storage

    [ "$(module_status storage)" = "FAILED" ]
    codes=$(module_issue_codes storage)
    [[ "$codes" == *"STORAGE_DEVICE_ALREADY_MOUNTED"* ]]
    ! grep -q '^fsck.ext4' "$STUB_CALL_LOG"
    ! grep -q '^mount UUID=' "$STUB_CALL_LOG"
}

@test "invalid storage config performs no UUID lookup fsck or mount" {
    stub_config_storages \
        "same-uuid:${DEST_MOUNT}:a:1" \
        "same-uuid:${DEST_MOUNT}:b:0"

    run_module storage

    [ "$(module_status storage)" = "FAILED" ]
    [ "$(module_reason storage)" = "STORAGE_CONFIG_INVALID" ]
    ! grep -Eq '^(blkid|fsck.ext4|mount )' "$STUB_CALL_LOG"
}

@test "no configured storages is a WARNING, not a failure" {
    stub_config_storages

    run_module storage

    [ "$(module_status storage)" = "WARNING" ]
    [ "$(module_reason storage)" = "STORAGE_NONE_CONFIGURED" ]
}

@test "the UUID retry is bounded and gives up" {
    stub_config_storages "uuid-missing:${DEST_MOUNT}:storage2:1"

    start=$(date +%s)
    run_module storage
    elapsed=$(( $(date +%s) - start ))

    [ "$(module_status storage)" = "FAILED" ]
    [ "$elapsed" -lt 20 ]
}
