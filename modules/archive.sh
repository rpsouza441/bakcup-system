#!/bin/bash
# =============================================================================
# archive.sh - Create and validate the local archive (ARC-01, ARC-02)
# =============================================================================
#
# Independent of cloud availability (D-77). V2 refused to create the TAR at all
# unless the cloud mount was mounted and healthy, so a cloud outage also cost
# the local artifact - the one copy that was still perfectly achievable.
#
# Runs after Docker has been restored (ARC-01), which is why the pipeline
# registers docker-restore as an ordinary module before this one.
#
# Exit codes: 0 = SUCCESS, 2 = WARNING, 1 = FAILED.
# =============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/config.sh"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/disk.sh"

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

DATA_DEST="${DATA_DEST:-}"
ARCHIVE_DIR="${ARCHIVE_DIR:-$DATA_DEST}"
SNAPSHOT_DIR="${DATA_DEST}/Atual"
MIN_FREE_GB="${MIN_FREE_GB:-50}"

# -----------------------------------------------------------------------------
# Guards
# -----------------------------------------------------------------------------
if [ -z "$ARCHIVE_DIR" ] || ! disk_dest_on_mounted_storage "$ARCHIVE_DIR"; then
    echo "Archive destination $ARCHIVE_DIR is not on mounted storage; refusing to write"
    add_issue ARCHIVE_DEST_NOT_MOUNTED "$ARCHIVE_DIR"
    emit ARCHIVE_DEST_NOT_MOUNTED \
        "Archive destination is not mounted; local snapshot remains valid but no archive was attempted"
    exit 1
fi

if [ ! -d "$SNAPSHOT_DIR" ]; then
    echo "Snapshot directory $SNAPSHOT_DIR does not exist"
    add_issue ARCHIVE_SNAPSHOT_MISSING "$SNAPSHOT_DIR"
    emit ARCHIVE_SNAPSHOT_MISSING "No snapshot to archive"
    exit 1
fi

if [ -z "$(find "$SNAPSHOT_DIR" -mindepth 1 -print -quit 2>/dev/null)" ]; then
    echo "Snapshot directory $SNAPSHOT_DIR is empty"
    add_issue ARCHIVE_SNAPSHOT_EMPTY "$SNAPSHOT_DIR"
    emit ARCHIVE_SNAPSHOT_EMPTY "Snapshot is empty; refusing to archive nothing"
    exit 1
fi

mkdir -p "$ARCHIVE_DIR"

# Check space before starting, not after an hour of compression has failed.
free_gb=$(disk_free_gb "$ARCHIVE_DIR") || free_gb=""
if [ -n "$free_gb" ]; then
    echo "Free space on $ARCHIVE_DIR: ${free_gb}GB (threshold ${MIN_FREE_GB}GB)"
    if [ "$free_gb" -lt "$MIN_FREE_GB" ]; then
        add_issue ARCHIVE_INSUFFICIENT_SPACE "${free_gb}GB free, need ${MIN_FREE_GB}GB"
        emit ARCHIVE_INSUFFICIENT_SPACE \
            "Only ${free_gb}GB free on $ARCHIVE_DIR; archive not attempted"
        echo "archive WARNING: insufficient space"
        exit 2
    fi
fi

# -----------------------------------------------------------------------------
# Create
#
# Compression goes to an .inprogress name and is renamed on success, so an
# interrupted run never leaves a file that looks like a finished archive - and
# retention can recognise and clean those remains.
# -----------------------------------------------------------------------------
HOST="$(hostname -s 2>/dev/null || hostname)"
STAMP="$(date +%Y-%m-%dT%H-%M-%S)"
ARCHIVE_NAME="backup_${HOST}_${STAMP}.tar.gz"
ARCHIVE_PATH="${ARCHIVE_DIR}/${ARCHIVE_NAME}"
INPROGRESS_PATH="${ARCHIVE_PATH}.inprogress"
MANIFEST_PATH="${ARCHIVE_PATH}.manifest.json"

case "${ARCHIVE_FORMAT:-tar.gz}" in
    tar.gz|tgz) TAR_FLAGS="-czf" ;;
    tar.zst)
        TAR_FLAGS="--zstd -cf"
        ARCHIVE_NAME="${ARCHIVE_NAME%.tar.gz}.tar.zst"
        ARCHIVE_PATH="${ARCHIVE_DIR}/${ARCHIVE_NAME}"
        INPROGRESS_PATH="${ARCHIVE_PATH}.inprogress"
        MANIFEST_PATH="${ARCHIVE_PATH}.manifest.json"
        ;;
    *) TAR_FLAGS="-czf" ;;
esac

echo "Archiving $SNAPSHOT_DIR"
echo "  into $ARCHIVE_PATH"

tar_rc=0
# shellcheck disable=SC2086  # TAR_FLAGS is intentionally word-split
tar $TAR_FLAGS "$INPROGRESS_PATH" \
    -C "$(dirname "$SNAPSHOT_DIR")" "$(basename "$SNAPSHOT_DIR")" || tar_rc=$?

if [ "$tar_rc" -ne 0 ]; then
    echo "tar failed with exit $tar_rc"
    rm -f "$INPROGRESS_PATH"
    add_issue ARCHIVE_TAR_FAILED "exit $tar_rc"
    emit ARCHIVE_TAR_FAILED "tar failed with exit $tar_rc; no archive produced"
    exit 1
fi

mv -f "$INPROGRESS_PATH" "$ARCHIVE_PATH"
echo "Archive created"

# -----------------------------------------------------------------------------
# Validate
# -----------------------------------------------------------------------------
echo "Verifying archive integrity"
if ! tar -tf "$ARCHIVE_PATH" >/dev/null 2>&1; then
    echo "Archive failed its integrity listing; removing it"
    rm -f "$ARCHIVE_PATH"
    add_issue ARCHIVE_CORRUPT "$ARCHIVE_NAME"
    emit ARCHIVE_CORRUPT "Archive was corrupt on creation and has been removed"
    exit 1
fi
echo "Integrity listing OK"

SIZE_BYTES=$(stat -c%s "$ARCHIVE_PATH" 2>/dev/null || echo "")
if [ -z "$SIZE_BYTES" ]; then
    add_issue ARCHIVE_HASH_FAILED "could not stat $ARCHIVE_NAME"
    emit ARCHIVE_HASH_FAILED "Archive exists but its size could not be read"
    exit 1
fi

echo "Computing SHA-256"
SHA256=$(sha256sum "$ARCHIVE_PATH" 2>/dev/null | awk '{print $1}')
if [ -z "$SHA256" ]; then
    add_issue ARCHIVE_HASH_FAILED "$ARCHIVE_NAME"
    emit ARCHIVE_HASH_FAILED "Could not compute the archive checksum"
    exit 1
fi
echo "SHA-256: $SHA256"

# -----------------------------------------------------------------------------
# Manifest
#
# Records the snapshot's own rsync status, so a restore can tell whether this
# archive came from a snapshot that had file-level errors (D-96).
# -----------------------------------------------------------------------------
RSYNC_STATUS="unknown"
RSYNC_REASON=""
if [ -n "${BACKUP_RUN_DIR:-}" ] && [ -f "${BACKUP_RUN_DIR}/result.json" ]; then
    RSYNC_STATUS=$(jq -r '.modules["rsync"].status // "unknown"' \
        "${BACKUP_RUN_DIR}/result.json" 2>/dev/null || echo "unknown")
    RSYNC_REASON=$(jq -r '.modules["rsync"].reason_code // ""' \
        "${BACKUP_RUN_DIR}/result.json" 2>/dev/null || echo "")
fi

if ! jq -n \
    --arg name "$ARCHIVE_NAME" \
    --arg size "$SIZE_BYTES" \
    --arg sha256 "$SHA256" \
    --arg created_utc "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg source "$SNAPSHOT_DIR" \
    --arg host "$HOST" \
    --arg run_id "${BACKUP_RUN_ID:-unknown}" \
    --arg snapshot_status "$RSYNC_STATUS" \
    --arg snapshot_reason "$RSYNC_REASON" \
    '{schema_version: 1, name: $name, size_bytes: $size, sha256: $sha256,
      created_utc: $created_utc, source: $source, host: $host, run_id: $run_id,
      snapshot_status: $snapshot_status, snapshot_reason: $snapshot_reason}' \
    > "$MANIFEST_PATH"; then
    add_issue ARCHIVE_MANIFEST_FAILED "$(basename "$MANIFEST_PATH")"
    emit ARCHIVE_MANIFEST_FAILED "Archive is valid but its manifest could not be written"
    exit 2
fi
echo "Manifest written to $MANIFEST_PATH"

# -----------------------------------------------------------------------------
# Report
# -----------------------------------------------------------------------------
if [ -n "${MODULE_METRICS_FILE:-}" ]; then
    jq -n \
        --arg archive_name "$ARCHIVE_NAME" \
        --arg archive_path "$ARCHIVE_PATH" \
        --arg manifest_path "$MANIFEST_PATH" \
        --arg size_bytes "$SIZE_BYTES" \
        --arg sha256 "$SHA256" \
        --arg snapshot_status "$RSYNC_STATUS" \
        '{archive_name: $archive_name, archive_path: $archive_path,
          manifest_path: $manifest_path, size_bytes: $size_bytes,
          sha256: $sha256, snapshot_status: $snapshot_status}' \
        > "$MODULE_METRICS_FILE"
fi

if [ -n "${MODULE_ARTIFACTS_FILE:-}" ]; then
    jq -n \
        --arg archive_path "$ARCHIVE_PATH" \
        --arg manifest_path "$MANIFEST_PATH" \
        --arg size_bytes "$SIZE_BYTES" \
        --arg sha256 "$SHA256" \
        '[{kind: "archive", path: $archive_path, size_bytes: $size_bytes, sha256: $sha256},
          {kind: "manifest", path: $manifest_path}]' \
        > "$MODULE_ARTIFACTS_FILE"
fi

# A snapshot that had file-level errors still produces an archive, but the
# result says so rather than presenting it as clean (D-96).
if [ "$RSYNC_STATUS" = "WARNING" ]; then
    emit "" "Archived a snapshot that reported ${RSYNC_REASON:-warnings}: ${ARCHIVE_NAME} ($SIZE_BYTES bytes)"
    echo "archive SUCCESS (from a warned snapshot)"
    exit 0
fi

emit "" "Created and verified ${ARCHIVE_NAME} ($SIZE_BYTES bytes)"
echo "archive SUCCESS"
exit 0
