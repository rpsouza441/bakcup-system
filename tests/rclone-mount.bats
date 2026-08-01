#!/usr/bin/env bats

load 'test_helper/common'

setup() {
    backup_test_setup
    export BACKUP_CONFIG="${TEST_TMP_DIR}/backup.conf"
    export RCLONE_CONFIG_FILE="${TEST_TMP_DIR}/rclone.conf"
    export RCLONE_BIN="${TEST_TMP_DIR}/rclone"
    export RCLONE_CALL_LOG="${TEST_TMP_DIR}/rclone.calls"
    : > "$RCLONE_CONFIG_FILE"
    cat > "$RCLONE_BIN" <<'EOF'
#!/bin/bash
printf '<%s>\n' "$@" > "$RCLONE_CALL_LOG"
EOF
    chmod +x "$RCLONE_BIN"
}

teardown() {
    backup_test_teardown
}

write_config() {
    cat > "$BACKUP_CONFIG" <<EOF
DATA_SOURCE="${TEST_TMP_DIR}/source"
DATA_DEST="${TEST_TMP_DIR}/dest"
RCLONE_CONFIG_FILE="$RCLONE_CONFIG_FILE"
RCLONE_MOUNTS=(
$1
)
EOF
}

@test "lists mounts from different rclone providers without rewriting them" {
    write_config '    "media|gdrive:Media|/mnt/media|writes"
    "archive|s3:bucket/archive|/mnt/archive|readonly"'

    run bash "${REPO_ROOT}/bin/rclone-mount" list

    [ "$status" -eq 0 ]
    [[ "$output" == *$'media\tgdrive:Media\t/mnt/media\twrites'* ]]
    [[ "$output" == *$'archive\ts3:bucket/archive\t/mnt/archive\treadonly'* ]]
}

@test "check resolves one named mount and validates the configured remote" {
    write_config '    "photos|gdrive:Pictures/Fotos|/FOTOS|readonly"'

    run bash "${REPO_ROOT}/bin/rclone-mount" check photos

    [ "$status" -eq 0 ]
    [[ "$output" == *"remote=gdrive:Pictures/Fotos"* ]]
    [[ "$output" == *"local=/FOTOS"* ]]
    [[ "$output" == *"mode=readonly"* ]]
}

@test "run passes a provider-neutral remote and readonly options as arguments" {
    local mount_dir="${TEST_TMP_DIR}/photos mount"
    write_config "    \"photos|gdrive:Pictures/Fotos|${mount_dir}|readonly\""

    run bash "${REPO_ROOT}/bin/rclone-mount" run photos

    [ "$status" -eq 0 ]
    grep -Fx '<gdrive:Pictures/Fotos>' "$RCLONE_CALL_LOG"
    grep -Fx "<${mount_dir}>" "$RCLONE_CALL_LOG"
    grep -Fx '<--read-only>' "$RCLONE_CALL_LOG"
    grep -Fx '<--vfs-cache-mode>' "$RCLONE_CALL_LOG"
    grep -Fx '<full>' "$RCLONE_CALL_LOG"
}

@test "rejects entries without a full rclone remote path" {
    write_config '    "bad|Pictures/Fotos|/FOTOS|readonly"'

    run bash "${REPO_ROOT}/bin/rclone-mount" check bad

    [ "$status" -ne 0 ]
    [[ "$output" == *"RCLONE_MOUNT_INVALID_REMOTE"* ]]
    [ ! -s "$RCLONE_CALL_LOG" ]
}

@test "rejects duplicate instance names before starting rclone" {
    write_config '    "media|gdrive:one|/mnt/one|writes"
    "media|gdrive:two|/mnt/two|full"'

    run bash "${REPO_ROOT}/bin/rclone-mount" run media

    [ "$status" -ne 0 ]
    [[ "$output" == *"RCLONE_MOUNT_DUPLICATE_NAME"* ]]
    [ ! -s "$RCLONE_CALL_LOG" ]
}
