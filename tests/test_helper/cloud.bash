#!/usr/bin/env bash
# =============================================================================
# cloud.bash - test helper for the archive/OneDrive phase
# =============================================================================
#
# The rclone stub is backed by a real directory tree, so promotion and retention
# act on something observable rather than on recorded intentions.
# =============================================================================

cloud_test_setup() {
    export STUB_RCLONE_ROOT="${TEST_TMP_DIR}/remote"
    export ONEDRIVE_REMOTE="onedrive:"
    export ONEDRIVE_PATH="SERVER-BACKUP"
    export ONEDRIVE_PARTIAL_DIR=".partial"
    export RCLONE_CONFIG_FILE="${TEST_TMP_DIR}/rclone.conf"
    export ARCHIVE_DIR="${DATA_DEST}"
    export UPLOAD_MAX_SECONDS=30

    mkdir -p "${STUB_RCLONE_ROOT}/${ONEDRIVE_PATH}/${ONEDRIVE_PARTIAL_DIR}"
    : > "$RCLONE_CONFIG_FILE"
}

# Absolute path of a remote object inside the fake remote.
remote_final() {
    printf '%s/%s/%s\n' "$STUB_RCLONE_ROOT" "$ONEDRIVE_PATH" "$1"
}

remote_partial() {
    printf '%s/%s/%s/%s\n' "$STUB_RCLONE_ROOT" "$ONEDRIVE_PATH" "$ONEDRIVE_PARTIAL_DIR" "$1"
}

# Creates a populated snapshot so archive has something real to compress.
make_snapshot() {
    mkdir -p "${DATA_DEST}/Atual/sub"
    printf 'alpha\n' > "${DATA_DEST}/Atual/one.txt"
    printf 'beta\n' > "${DATA_DEST}/Atual/sub/two.txt"
}

# Places a pre-existing remote archive with a given age in days.
seed_remote_archive() {
    local name="$1" age_days="$2"
    local path
    path=$(remote_final "$name")
    mkdir -p "$(dirname "$path")"
    printf 'archive contents\n' > "$path"
    touch -d "${age_days} days ago" "$path"
}

seed_remote_partial() {
    local name="$1" age_hours="$2"
    local path
    path=$(remote_partial "$name")
    mkdir -p "$(dirname "$path")"
    printf 'partial contents\n' > "$path"
    touch -d "${age_hours} hours ago" "$path"
}

seed_local_archive() {
    local name="$1" age_days="$2"
    printf 'archive contents\n' > "${ARCHIVE_DIR}/${name}"
    touch -d "${age_days} days ago" "${ARCHIVE_DIR}/${name}"
}

# The archive path this run produced, taken from run state.
archive_path_from_state() {
    state_get '.modules["archive"].metrics.archive_path'
}

archive_name_from_state() {
    basename "$(archive_path_from_state)"
}
