#!/bin/bash
# =============================================================================
# cloud-upload.sh - Provider-neutral rclone upload, verify and promote
# =============================================================================
#
# Sequence: copyto into .partial -> verify the remote object -> rename to the
# final name -> upload the manifest. Nothing is ever written to the final name
# before it has been verified, which is the invariant retention relies on: a
# remote file bearing the final name is a complete, verified archive (D-88).
#
# Replaces V2's `timeout 300 cp` into the rclone VFS mount, which was unsound in
# three separate ways: the copy returned once data was in the local cache rather
# than at the remote; the size check that followed read that same cache; and each
# retry restarted the copy against the *final* filename, so a failing attempt
# truncated a possibly good previous archive.
#
# Exit codes: 0 = SUCCESS, 2 = WARNING, 1 = FAILED. A failure here leaves the
# local archive valid and only the cloud dimension failed (D-94).
# =============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/config.sh"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/cloud.sh"

config_load "$SCRIPT_DIR" || true
config_apply_defaults

ISSUES=$(mktemp)
trap 'rm -f "$ISSUES"' EXIT

add_issue() { printf '%s\t%s\n' "$1" "$2" >> "$ISSUES"; }

emit() { # emit <reason> <summary>
    if [ -n "$1" ] && [ -n "${MODULE_REASON_FILE:-}" ]; then
        printf '%s\n' "$1" > "$MODULE_REASON_FILE"
    fi
    if [ -n "${MODULE_SUMMARY_FILE:-}" ]; then
        printf '%s\n' "$2" > "$MODULE_SUMMARY_FILE"
    fi
    if [ -n "${MODULE_ISSUES_FILE:-}" ] && [ -s "$ISSUES" ]; then
        jq -R -s -c '
            split("\n") | map(select(length > 0)) | map(split("\t"))
            | map({ code: .[0], context: (.[1] // "") })
        ' < "$ISSUES" > "$MODULE_ISSUES_FILE"
    fi
}

# -----------------------------------------------------------------------------
# Find what the archive module produced, from run state rather than by guessing
# at filenames.
# -----------------------------------------------------------------------------
ARCHIVE_PATH=""
MANIFEST_PATH=""
LOCAL_SIZE=""
LOCAL_SHA256=""

if [ -n "${BACKUP_RUN_DIR:-}" ] && [ -f "${BACKUP_RUN_DIR}/result.json" ]; then
    ARCHIVE_PATH=$(jq -r '.modules["archive"].metrics.archive_path // ""' \
        "${BACKUP_RUN_DIR}/result.json" 2>/dev/null || echo "")
    MANIFEST_PATH=$(jq -r '.modules["archive"].metrics.manifest_path // ""' \
        "${BACKUP_RUN_DIR}/result.json" 2>/dev/null || echo "")
    LOCAL_SHA256=$(jq -r '.modules["archive"].metrics.sha256 // ""' \
        "${BACKUP_RUN_DIR}/result.json" 2>/dev/null || echo "")
fi

if [ -z "$ARCHIVE_PATH" ] || [ ! -f "$ARCHIVE_PATH" ]; then
    echo "No archive available to upload (looked for '${ARCHIVE_PATH:-nothing}')"
    add_issue CLOUD_NO_ARCHIVE "${ARCHIVE_PATH:-none}"
    emit CLOUD_NO_ARCHIVE "No archive to upload"
    exit 1
fi

ARCHIVE_NAME="$(basename "$ARCHIVE_PATH")"
LOCAL_SIZE=$(stat -c%s "$ARCHIVE_PATH")

echo "Archive:    $ARCHIVE_PATH"
echo "Size:       $LOCAL_SIZE bytes"
echo "Remote:     $(cloud_final_path "$ARCHIVE_NAME")"
echo "Staging:    $(cloud_partial_path "$ARCHIVE_NAME")"
echo

if ! command -v rclone >/dev/null 2>&1; then
    add_issue CLOUD_RCLONE_MISSING "rclone"
    emit CLOUD_RCLONE_MISSING "rclone is not installed; archive stays local only"
    exit 1
fi

if [ -z "${RCLONE_REMOTE:-}" ]; then
    add_issue CLOUD_REMOTE_NOT_CONFIGURED "RCLONE_REMOTE"
    emit CLOUD_REMOTE_NOT_CONFIGURED \
        "No rclone remote configured; set RCLONE_REMOTE after running rclone config"
    exit 1
fi

if ! cloud_available; then
    echo "Remote $(cloud_final_dir) is not reachable"
    add_issue CLOUD_REMOTE_UNREACHABLE "$(cloud_final_dir)"
    emit CLOUD_REMOTE_UNREACHABLE \
        "Remote unreachable; the local archive is valid but is not offsite"
    exit 1
fi

# -----------------------------------------------------------------------------
# 1. Upload to the staging name (OD-01)
# -----------------------------------------------------------------------------
PARTIAL_TARGET="$(cloud_partial_path "$ARCHIVE_NAME")"
FINAL_TARGET="$(cloud_final_path "$ARCHIVE_NAME")"

echo "Uploading (ceiling ${UPLOAD_MAX_SECONDS}s, stalls detected by rclone)"
upload_rc=0
cloud_upload "$ARCHIVE_PATH" "$PARTIAL_TARGET" || upload_rc=$?

if [ "$upload_rc" -eq 124 ]; then
    echo "Upload hit the ${UPLOAD_MAX_SECONDS}s ceiling"
    add_issue CLOUD_UPLOAD_TIMEOUT "${UPLOAD_MAX_SECONDS}s"
    emit CLOUD_UPLOAD_TIMEOUT \
        "Upload exceeded ${UPLOAD_MAX_SECONDS}s and was aborted; nothing was promoted"
    exit 1
fi

if [ "$upload_rc" -ne 0 ]; then
    echo "Upload failed with exit $upload_rc"
    add_issue CLOUD_UPLOAD_FAILED "exit $upload_rc"
    emit CLOUD_UPLOAD_FAILED "Upload failed; nothing was promoted"
    exit 1
fi
echo "Upload finished"

# -----------------------------------------------------------------------------
# 2. Verify the remote object (OD-02)
#
# rclone already verifies the backend checksum at the end of the transfer and
# fails on mismatch. This is the independent confirmation that the object exists
# with the expected size, plus a record of whatever hash the backend reports.
# The algorithm is not assumed because rclone backends expose different hashes.
# -----------------------------------------------------------------------------
REMOTE_SIZE=$(cloud_remote_size "$PARTIAL_TARGET" || echo "")
REMOTE_HASHES=$(cloud_remote_hashes "$PARTIAL_TARGET" || echo '{}')

if [ -z "$REMOTE_SIZE" ]; then
    echo "Uploaded object not found on the remote"
    add_issue CLOUD_REMOTE_MISSING "$PARTIAL_TARGET"
    emit CLOUD_REMOTE_MISSING "Upload reported success but the object is not there"
    exit 1
fi

echo "Remote size: $REMOTE_SIZE (local $LOCAL_SIZE)"
if [ "$REMOTE_SIZE" != "$LOCAL_SIZE" ]; then
    echo "Size mismatch; leaving the object unpromoted for inspection"
    add_issue CLOUD_SIZE_MISMATCH "remote $REMOTE_SIZE vs local $LOCAL_SIZE"
    emit CLOUD_SIZE_MISMATCH \
        "Remote size $REMOTE_SIZE does not match local $LOCAL_SIZE; not promoted"
    exit 1
fi

echo "Remote hashes: $REMOTE_HASHES"

if [ "${RCLONE_DEEP_VERIFY:-0}" = "1" ]; then
    deep_rc=0
    cloud_deep_verify "$ARCHIVE_PATH" "$PARTIAL_TARGET" || deep_rc=$?
    if [ "$deep_rc" -eq 1 ]; then
        add_issue CLOUD_VERIFY_FAILED "hash comparison failed"
        emit CLOUD_VERIFY_FAILED "Deep verification failed; not promoted"
        exit 1
    fi
fi

# -----------------------------------------------------------------------------
# 3. Promote (OD-02)
# -----------------------------------------------------------------------------
echo "Verification passed; promoting to the final name"
if ! cloud_promote "$PARTIAL_TARGET" "$FINAL_TARGET"; then
    echo "Promotion failed; the object remains under the staging name"
    add_issue CLOUD_PROMOTE_FAILED "$ARCHIVE_NAME"
    emit CLOUD_PROMOTE_FAILED \
        "Object verified but could not be renamed; it stays in the staging area"
    exit 1
fi
echo "Promoted to $FINAL_TARGET"

# -----------------------------------------------------------------------------
# 4. Manifest, after promotion so it only ever describes a verified archive
# -----------------------------------------------------------------------------
manifest_uploaded="no"
if [ -n "$MANIFEST_PATH" ] && [ -f "$MANIFEST_PATH" ]; then
    if cloud_upload "$MANIFEST_PATH" "$(cloud_final_path "$(basename "$MANIFEST_PATH")")"; then
        manifest_uploaded="yes"
        echo "Manifest uploaded"
    else
        echo "Manifest upload failed"
        add_issue CLOUD_MANIFEST_UPLOAD_FAILED "$(basename "$MANIFEST_PATH")"
    fi
fi

# -----------------------------------------------------------------------------
# Report
# -----------------------------------------------------------------------------
if [ -n "${MODULE_METRICS_FILE:-}" ]; then
    jq -n \
        --arg archive_name "$ARCHIVE_NAME" \
        --arg remote_path "$FINAL_TARGET" \
        --arg local_size "$LOCAL_SIZE" \
        --arg remote_size "$REMOTE_SIZE" \
        --arg local_sha256 "$LOCAL_SHA256" \
        --argjson remote_hashes "$REMOTE_HASHES" \
        --arg manifest_uploaded "$manifest_uploaded" \
        '{archive_name: $archive_name, remote_path: $remote_path,
          local_size_bytes: $local_size, remote_size_bytes: $remote_size,
          local_sha256: $local_sha256, remote_hashes: $remote_hashes,
          manifest_uploaded: $manifest_uploaded}' \
        > "$MODULE_METRICS_FILE"
fi

if [ -n "${MODULE_ARTIFACTS_FILE:-}" ]; then
    jq -n --arg remote_path "$FINAL_TARGET" --arg size "$REMOTE_SIZE" \
        '[{kind: "remote_archive", path: $remote_path, size_bytes: $size}]' \
        > "$MODULE_ARTIFACTS_FILE"
fi

if [ "$manifest_uploaded" = "no" ] && [ -n "$MANIFEST_PATH" ] && [ -f "$MANIFEST_PATH" ]; then
    emit CLOUD_MANIFEST_UPLOAD_FAILED \
        "Archive uploaded and verified, but its manifest did not upload"
    echo "cloud-upload WARNING: manifest not uploaded"
    exit 2
fi

emit "" "Uploaded and verified $ARCHIVE_NAME ($REMOTE_SIZE bytes)"
echo "cloud-upload SUCCESS"
exit 0
