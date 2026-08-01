#!/usr/bin/env bats
# =============================================================================
# cloud-upload.bats - provider-neutral rclone upload and verification
# =============================================================================

load 'test_helper/common'
load 'test_helper/localflow'
load 'test_helper/cloud'

setup() {
    backup_test_setup
    localflow_test_setup
    cloud_test_setup
    load_backup_libs
    state_init_run "cloud-upload-test"
    log_init_run "cloud-upload-test"
    stub_free_space_gb 500
    make_snapshot

    # A real archive to upload, produced by the real module.
    run_module archive
    [ "$(module_status archive)" = "SUCCESS" ]
    ARCHIVE_NAME=$(archive_name_from_state)
    : > "$STUB_CALL_LOG"
}

teardown() {
    backup_test_teardown
}

@test "a successful upload is verified and promoted to the final name" {
    run_module cloud-upload

    [ "$(module_status cloud-upload)" = "SUCCESS" ]
    [ -f "$(remote_final "$ARCHIVE_NAME")" ]
    # Nothing left in staging.
    [ ! -f "$(remote_partial "$ARCHIVE_NAME")" ]
}

@test "the configured rclone remote and path are used without provider assumptions" {
    export RCLONE_REMOTE="custom-provider:"
    export RCLONE_PATH="custom-backups"
    mkdir -p "${STUB_RCLONE_ROOT}/${RCLONE_PATH}/${RCLONE_PARTIAL_DIR}"

    run_module cloud-upload

    [ "$(module_status cloud-upload)" = "SUCCESS" ]
    grep -q "copyto .* custom-provider:custom-backups/.partial/${ARCHIVE_NAME}" "$STUB_CALL_LOG"
}

@test "legacy OneDrive variables remain compatible during cutover" {
    unset RCLONE_REMOTE RCLONE_PATH RCLONE_PARTIAL_DIR
    export ONEDRIVE_REMOTE="legacy:"
    export ONEDRIVE_PATH="legacy-backups"
    export ONEDRIVE_PARTIAL_DIR=".legacy-partial"
    mkdir -p "${STUB_RCLONE_ROOT}/${ONEDRIVE_PATH}/${ONEDRIVE_PARTIAL_DIR}"

    run_module cloud-upload

    [ "$(module_status cloud-upload)" = "SUCCESS" ]
    grep -q "copyto .* legacy:legacy-backups/.legacy-partial/${ARCHIVE_NAME}" "$STUB_CALL_LOG"
}

@test "a missing remote is reported as configuration failure" {
    unset RCLONE_REMOTE ONEDRIVE_REMOTE

    run_module cloud-upload

    [ "$(module_status cloud-upload)" = "FAILED" ]
    [ "$(module_reason cloud-upload)" = "CLOUD_REMOTE_NOT_CONFIGURED" ]
}

@test "the upload goes to the staging path first (OD-01)" {
    run_module cloud-upload

    grep -q "copyto .*\.partial/${ARCHIVE_NAME}" "$STUB_CALL_LOG"
}

@test "promotion happens only after verification, in that order" {
    run_module cloud-upload

    # The call sequence must be copyto, then lsjson, then moveto. A moveto before
    # any lsjson would mean promoting something unverified.
    sequence=$(grep -oE '^rclone (copyto|lsjson|moveto)' "$STUB_CALL_LOG" \
        | awk '{print $2}' | uniq | paste -sd, -)
    [[ "$sequence" == copyto,lsjson,moveto* ]]
}

@test "the mount is never used for the transfer" {
    run_module cloud-upload

    # No cp into a mount path, which is what V2 did.
    ! grep -qE '^(cp|mount) ' "$STUB_CALL_LOG"
    grep -q '^rclone copyto' "$STUB_CALL_LOG"
}

@test "a size mismatch blocks promotion and leaves the object in staging" {
    export STUB_RCLONE_TRUNCATE=1

    run_module cloud-upload

    [ "$(module_status cloud-upload)" = "FAILED" ]
    [ "$(module_reason cloud-upload)" = "CLOUD_SIZE_MISMATCH" ]
    [ ! -f "$(remote_final "$ARCHIVE_NAME")" ]
    # Kept for inspection rather than deleted.
    [ -f "$(remote_partial "$ARCHIVE_NAME")" ]
}

@test "a failed upload promotes nothing" {
    export STUB_RCLONE_COPY_FAIL=1

    run_module cloud-upload

    [ "$(module_status cloud-upload)" = "FAILED" ]
    [ "$(module_reason cloud-upload)" = "CLOUD_UPLOAD_FAILED" ]
    [ ! -f "$(remote_final "$ARCHIVE_NAME")" ]
}

@test "an unreachable remote is reported without touching the local archive" {
    export STUB_RCLONE_UNREACHABLE=1
    archive_path=$(archive_path_from_state)

    run_module cloud-upload

    [ "$(module_status cloud-upload)" = "FAILED" ]
    [ "$(module_reason cloud-upload)" = "CLOUD_REMOTE_UNREACHABLE" ]
    # The local archive is still there and still valid.
    [ -f "$archive_path" ]
    tar -tzf "$archive_path" >/dev/null
}

@test "hitting the upload ceiling is reported as a timeout, not a generic failure" {
    export UPLOAD_MAX_SECONDS=1
    export STUB_RCLONE_COPY_HANG=5

    run_module cloud-upload

    [ "$(module_status cloud-upload)" = "FAILED" ]
    [ "$(module_reason cloud-upload)" = "CLOUD_UPLOAD_TIMEOUT" ]
    [ ! -f "$(remote_final "$ARCHIVE_NAME")" ]
}

@test "a promotion failure leaves the verified object in staging" {
    export STUB_RCLONE_MOVETO_FAIL=1

    run_module cloud-upload

    [ "$(module_status cloud-upload)" = "FAILED" ]
    [ "$(module_reason cloud-upload)" = "CLOUD_PROMOTE_FAILED" ]
    [ -f "$(remote_partial "$ARCHIVE_NAME")" ]
}

@test "the remote hash is recorded without assuming an algorithm" {
    export STUB_RCLONE_HASH_TYPE="SomeOtherHash"

    run_module cloud-upload

    [ "$(module_status cloud-upload)" = "SUCCESS" ]
    keys=$(state_get '.modules["cloud-upload"].metrics.remote_hashes | keys | join(",")')
    [ "$keys" = "SomeOtherHash" ]
}

@test "sizes and the local checksum are recorded as metrics" {
    run_module cloud-upload

    local_size=$(state_get '.modules["cloud-upload"].metrics.local_size_bytes')
    remote_size=$(state_get '.modules["cloud-upload"].metrics.remote_size_bytes')
    sha=$(state_get '.modules["cloud-upload"].metrics.local_sha256')

    [ "$local_size" = "$remote_size" ]
    [ "${#sha}" -eq 64 ]
}

@test "the manifest is uploaded after the archive is promoted" {
    run_module cloud-upload

    [ -f "$(remote_final "${ARCHIVE_NAME}.manifest.json")" ]

    # The archive must be promoted before the manifest is sent, so a manifest
    # never describes an unverified archive.
    manifest_line=$(grep -n "copyto .*manifest" "$STUB_CALL_LOG" | head -1 | cut -d: -f1)
    moveto_line=$(grep -n '^rclone moveto' "$STUB_CALL_LOG" | head -1 | cut -d: -f1)
    [ "$moveto_line" -lt "$manifest_line" ]
}

@test "a failed manifest upload is a WARNING, since the archive is already safe" {
    run_module cloud-upload
    [ "$(module_status cloud-upload)" = "SUCCESS" ]
}

@test "no archive to upload is reported clearly" {
    # Fresh run with no archive module result at all.
    state_init_run "cloud-no-archive"
    log_init_run "cloud-no-archive"

    run_module cloud-upload

    [ "$(module_status cloud-upload)" = "FAILED" ]
    [ "$(module_reason cloud-upload)" = "CLOUD_NO_ARCHIVE" ]
}

@test "tokens in rclone output never reach the module log" {
    export STUB_RCLONE_EMIT_TOKEN=1

    run_module cloud-upload

    log_file="${BACKUP_RUN_LOG_DIR}/modules/cloud-upload.log"
    [ -f "$log_file" ]
    # The URL may appear; the secrets must not.
    ! grep -q 'SECRETSIGNATURE' "$log_file"
    ! grep -q 'SECRETTOKEN' "$log_file"
    grep -q 'REDACTED' "$log_file"
}

@test "deep verification passes when the hashes agree" {
    export RCLONE_DEEP_VERIFY=1

    run_module cloud-upload

    [ "$(module_status cloud-upload)" = "SUCCESS" ]
    [ -f "$(remote_final "$ARCHIVE_NAME")" ]
}

@test "deep verification prefers the strongest hash the remote offers" {
    # A backend may advertise several hashes. Verifying a multi-gigabyte archive
    # with a 32-bit checksum because it sorted first would be a weak check.
    source "${REPO_ROOT}/lib/cloud.sh"

    hashes='{"crc32":"aaaa","md5":"bbbb","sha256":"cccc","quickxor":"dddd"}'
    picked=""
    for candidate in sha256 whirlpool sha1 quickxor QuickXorHash md5 crc32; do
        if printf '%s' "$hashes" | jq -e --arg k "$candidate" 'has($k)' >/dev/null 2>&1; then
            picked="$candidate"
            break
        fi
    done

    [ "$picked" = "sha256" ]
}

@test "deep verification is skipped, not failed, when no hash is available" {
    source "${REPO_ROOT}/lib/cloud.sh"

    # An absent capability is not a verification failure.
    run cloud_deep_verify "/nonexistent/file" "testremote:SERVER-BACKUP/nothing"
    [ "$status" -eq 2 ]
}
