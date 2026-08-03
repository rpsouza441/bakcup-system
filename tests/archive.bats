#!/usr/bin/env bats
# =============================================================================
# archive.bats - ARC-01, ARC-02: creation, validation, manifest
# =============================================================================

load 'test_helper/common'
load 'test_helper/localflow'
load 'test_helper/cloud'

setup() {
    backup_test_setup
    localflow_test_setup
    cloud_test_setup
    load_backup_libs
    state_init_run "archive-test"
    log_init_run "archive-test"
    stub_free_space_gb 500
    make_snapshot
}

teardown() {
    backup_test_teardown
}

@test "a populated snapshot produces a verified archive" {
    run_module archive

    [ "$(module_status archive)" = "SUCCESS" ]
    path=$(archive_path_from_state)
    [ -f "$path" ]
    tar -tzf "$path" >/dev/null
}

@test "the archive name carries the host and a readable timestamp" {
    run_module archive

    name=$(archive_name_from_state)
    [[ "$name" == backup_* ]]
    [[ "$name" == *.tar.gz ]]
    # backup_<host>_YYYY-MM-DDTHH-MM-SS.tar.gz
    [[ "$name" =~ ^backup_.+_[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}-[0-9]{2}-[0-9]{2}\.tar\.gz$ ]]
}

@test "size and SHA-256 are recorded (ARC-02)" {
    run_module archive

    size=$(state_get '.modules["archive"].metrics.size_bytes')
    sha=$(state_get '.modules["archive"].metrics.sha256')
    path=$(archive_path_from_state)

    [ "$size" = "$(stat -c%s "$path")" ]
    [ "$sha" = "$(sha256sum "$path" | awk '{print $1}')" ]
    [ "${#sha}" -eq 64 ]
}

@test "the archive and manifest are recorded as artifacts" {
    run_module archive

    kinds=$(state_get '.modules["archive"].artifacts[].kind' | sort | tr '\n' ' ')
    [ "$kinds" = "archive manifest " ]
}

@test "the manifest describes the archive and the snapshot it came from" {
    run_module archive

    manifest=$(state_get '.modules["archive"].metrics.manifest_path')
    [ -f "$manifest" ]

    [ "$(jq -r '.sha256' "$manifest")" = "$(state_get '.modules["archive"].metrics.sha256')" ]
    [ "$(jq -r '.run_id' "$manifest")" = "archive-test" ]
    [ -n "$(jq -r '.created_utc' "$manifest")" ]
    [ -n "$(jq -r '.host' "$manifest")" ]
}

@test "the manifest records that the snapshot had warnings (D-96)" {
    # Archive a snapshot whose rsync reported a partial transfer: the artifact is
    # still produced, but a restore must be able to tell.
    module_register rsync
    module_set_result rsync WARNING 23 RSYNC_PARTIAL_TRANSFER "2 files failed"

    run_module archive

    [ "$(module_status archive)" = "SUCCESS" ]
    manifest=$(state_get '.modules["archive"].metrics.manifest_path')
    [ "$(jq -r '.snapshot_status' "$manifest")" = "WARNING" ]
    [ "$(jq -r '.snapshot_reason' "$manifest")" = "RSYNC_PARTIAL_TRANSFER" ]
}

@test "a missing snapshot directory fails without producing anything" {
    rm -rf "${DATA_DEST}/Atual"

    run_module archive

    [ "$(module_status archive)" = "FAILED" ]
    [ "$(module_reason archive)" = "ARCHIVE_SNAPSHOT_MISSING" ]
    [ -z "$(find "$ARCHIVE_DIR" -name 'backup_*' -print -quit)" ]
}

@test "an unmounted archive destination fails before creating a directory" {
    export ARCHIVE_DIR="${TEST_TMP_DIR}/unmounted/archive"
    export STUB_DF_MOUNT="/"

    run_module archive

    [ "$(module_status archive)" = "FAILED" ]
    [ "$(module_reason archive)" = "ARCHIVE_DEST_NOT_MOUNTED" ]
    [ ! -e "$ARCHIVE_DIR" ]
}

@test "an empty snapshot directory is refused" {
    rm -rf "${DATA_DEST}/Atual"
    mkdir -p "${DATA_DEST}/Atual"

    run_module archive

    [ "$(module_status archive)" = "FAILED" ]
    [ "$(module_reason archive)" = "ARCHIVE_SNAPSHOT_EMPTY" ]
}

@test "insufficient space is a WARNING and no compression is attempted" {
    stub_free_space_gb 1
    export MIN_FREE_GB=500

    run_module archive

    [ "$(module_status archive)" = "WARNING" ]
    [ "$(module_reason archive)" = "ARCHIVE_INSUFFICIENT_SPACE" ]
    [ -z "$(find "$ARCHIVE_DIR" -name 'backup_*' -print -quit)" ]
}

@test "a corrupt archive is detected and removed" {
    # Shadow tar with one that writes rubbish, so the integrity listing fails.
    mkdir -p "${TEST_TMP_DIR}/badtar"
    cat > "${TEST_TMP_DIR}/badtar/tar" <<'EOS'
#!/bin/bash
# Emulate a tar that "succeeds" but produces an unreadable archive.
for arg in "$@"; do
    case "$arg" in
        -t*) exit 2 ;;
    esac
done
target=""
prev=""
for arg in "$@"; do
    case "$prev" in
        -czf) target="$arg" ;;
    esac
    prev="$arg"
done
[ -n "$target" ] && printf 'not a real archive\n' > "$target"
exit 0
EOS
    chmod +x "${TEST_TMP_DIR}/badtar/tar"

    PATH="${TEST_TMP_DIR}/badtar:${PATH}" run_module archive

    [ "$(module_status archive)" = "FAILED" ]
    [ "$(module_reason archive)" = "ARCHIVE_CORRUPT" ]
    # The bad file must not be left behind looking like a backup.
    [ -z "$(find "$ARCHIVE_DIR" -name 'backup_*.tar.gz' -print -quit)" ]
}

@test "the archive is built under a temporary name and renamed on success" {
    run_module archive

    # No .inprogress remains, and the final name exists.
    [ -z "$(find "$ARCHIVE_DIR" -name '*.inprogress' -print -quit)" ]
    [ -f "$(archive_path_from_state)" ]
}

@test "archive succeeds while the cloud is unreachable (D-77)" {
    # The V2 defect: tar-backup.sh refused to create the local TAR at all unless
    # the OneDrive mount was healthy, so a cloud outage cost the local copy too.
    export STUB_RCLONE_UNREACHABLE=1

    run_module archive

    [ "$(module_status archive)" = "SUCCESS" ]
    [ -f "$(archive_path_from_state)" ]
}

@test "no rclone call is made by the archive module at all" {
    run_module archive

    [ "$(module_status archive)" = "SUCCESS" ]
    ! grep -q '^rclone ' "$STUB_CALL_LOG"
}
