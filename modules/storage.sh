#!/bin/bash
# =============================================================================
# storage.sh - Mount physical storages by UUID (LOCAL-01)
# =============================================================================
#
# Replaces services/storage-mounts.sh. The behavioural change is what happens
# on failure: V2 called `exit 1` for a critical disk, aborting the whole chain
# including the Docker restore. Here the module returns FAILED only when the
# disk holding the backup destination is unusable (D-61); any other disk
# failing is a WARNING, and the runner's dependency rules take care of the
# rest.
#
# fsck.ext4 -y before mounting is retained deliberately (D-58). What changes is
# that its exit code is classified and reported instead of discarded (D-59),
# and that it never decides the module's outcome on its own (D-60) - only
# whether the filesystem mounted does.
#
# Exit codes: 0 = SUCCESS, 2 = WARNING, 1 = FAILED.
# =============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/config.sh"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/disk.sh"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/storage-config.sh"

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
# wait_for_uuid UUID -> echoes the device path
# -----------------------------------------------------------------------------
wait_for_uuid() {
    local uuid="$1"
    local attempts="${UUID_CHECK_ATTEMPTS:-6}"
    local interval="${UUID_CHECK_INTERVAL:-10}"
    local attempt=0 device

    while [ "$attempt" -lt "$attempts" ]; do
        device=$(blkid -U "$uuid" 2>/dev/null || true)
        if [ -n "$device" ]; then
            printf '%s\n' "$device"
            return 0
        fi
        attempt=$((attempt + 1))
        [ "$attempt" -lt "$attempts" ] && sleep "$interval"
    done
    return 1
}

# -----------------------------------------------------------------------------
# classify_fsck DEVICE LABEL CODE
#
# Records what fsck found. Code 4 is the one that matters most: it means
# uncorrected errors remain, i.e. the disk is failing. With disks that cannot
# be replaced right now, getting that into the report instead of a log file is
# the whole point.
# -----------------------------------------------------------------------------
FSCK_PRIMARY=""
FSCK_SEVERITY=0

note_fsck_primary() { # note_fsck_primary <code> <severity>
    if [ "$2" -gt "$FSCK_SEVERITY" ]; then
        FSCK_SEVERITY="$2"
        FSCK_PRIMARY="$1"
    fi
}

classify_fsck() {
    local device="$1" label="$2" code="$3"

    case "$code" in
        0)
            echo "  fsck: clean"
            return 0
            ;;
        1)
            echo "  fsck: errors corrected"
            add_issue STORAGE_FSCK_REPAIRED "$label ($device)"
            note_fsck_primary STORAGE_FSCK_REPAIRED 1
            ;;
        2)
            echo "  fsck: errors corrected, reboot advised"
            add_issue STORAGE_FSCK_REBOOT_ADVISED "$label ($device)"
            note_fsck_primary STORAGE_FSCK_REBOOT_ADVISED 2
            ;;
        4)
            echo "  fsck: UNCORRECTED ERRORS REMAIN - this disk is failing"
            add_issue STORAGE_FSCK_UNCORRECTED "$label ($device)"
            note_fsck_primary STORAGE_FSCK_UNCORRECTED 4
            ;;
        *)
            echo "  fsck: operational failure (exit $code)"
            add_issue STORAGE_FSCK_FAILED "$label ($device) exit $code"
            note_fsck_primary STORAGE_FSCK_FAILED 3
            ;;
    esac
    return 1
}

# -----------------------------------------------------------------------------
# Process each storage
# -----------------------------------------------------------------------------
if [ "$(storages_count)" -eq 0 ]; then
    add_issue STORAGE_NONE_CONFIGURED "STORAGES is empty"
    emit STORAGE_NONE_CONFIGURED "No storages are configured; nothing to mount"
    echo "storage WARNING: no storages configured"
    exit 2
fi

if ! storage_config_is_valid; then
    while IFS=$'\t' read -r code context; do
        [ -n "$code" ] || continue
        add_issue "$code" "$context"
        echo "storage config invalid: $code: $context"
    done < <(storage_config_issues)
    emit STORAGE_CONFIG_INVALID \
        "Storage configuration is invalid; no UUID lookup, fsck or mount was attempted"
    echo "storage FAILED: invalid configuration"
    exit 1
fi

# storage.sh is also useful as a standalone diagnostic. Fail closed here even
# when the base preflight was not run: a missing inspection/fsck command must
# never degrade into an unchecked mount or a skipped filesystem check.
MISSING_COMMANDS=()
for required_command in blkid mountpoint findmnt mount fsck.ext4; do
    command -v "$required_command" >/dev/null 2>&1 || \
        MISSING_COMMANDS+=("$required_command")
done

if [ "${#MISSING_COMMANDS[@]}" -gt 0 ]; then
    missing_list="${MISSING_COMMANDS[*]}"
    add_issue STORAGE_COMMAND_MISSING "$missing_list"
    emit STORAGE_COMMAND_MISSING \
        "Required storage command(s) missing: $missing_list; no disk mutation was attempted"
    echo "storage FAILED: missing required command(s): $missing_list"
    exit 1
fi

DEST_MOUNT=""
if [ -n "${DATA_DEST:-}" ]; then
    DEST_MOUNT=$(storage_mount_for_path "$DATA_DEST" || true)
fi

if [ -n "$DEST_MOUNT" ]; then
    echo "Backup destination lives on $DEST_MOUNT"
else
    echo "No configured storage matches DATA_DEST=${DATA_DEST:-}; no disk is destination-critical"
fi

MOUNTED=0
FAILED=0
WARNED=0
DEST_OK=1
[ -n "$DEST_MOUNT" ] && DEST_OK=0

for entry in "${STORAGES[@]}"; do
    # The fourth field is V2's CRITICAL flag. It is parsed so existing config
    # files stay valid, but it is deliberately not used: criticality is now
    # derived from whether the disk actually holds the backup destination
    # (D-61), which is the thing that determines whether a snapshot is
    # possible. A hand-maintained flag could disagree with reality.
    # shellcheck disable=SC2034
    IFS=':' read -r uuid mount_point label critical <<< "$entry"
    label="${label:-$mount_point}"
    echo
    echo "=== $label ($mount_point) ==="

    is_dest=0
    [ -n "$DEST_MOUNT" ] && [ "$mount_point" = "$DEST_MOUNT" ] && is_dest=1

    if disk_is_mountpoint "$mount_point"; then
        echo "  already mounted"
        MOUNTED=$((MOUNTED + 1))
        [ "$is_dest" = "1" ] && DEST_OK=1
        continue
    fi

    if ! device=$(wait_for_uuid "$uuid"); then
        echo "  UUID $uuid not found"
        add_issue STORAGE_UUID_NOT_FOUND "$label (UUID $uuid)"
        FAILED=$((FAILED + 1))
        continue
    fi
    echo "  UUID $uuid -> $device"

    mounted_at=$(disk_device_mountpoint "$device" || true)
    if [ -n "$mounted_at" ]; then
        echo "  device is already mounted at $mounted_at; refusing fsck and a second mount"
        add_issue STORAGE_DEVICE_ALREADY_MOUNTED "$label ($device at $mounted_at)"
        FAILED=$((FAILED + 1))
        continue
    fi

    fsck_code=0
    fsck.ext4 -y "$device" || fsck_code=$?
    classify_fsck "$device" "$label" "$fsck_code" || WARNED=$((WARNED + 1))

    mkdir -p "$mount_point"
    if ! mount UUID="$uuid" "$mount_point"; then
        echo "  mount failed"
        add_issue STORAGE_MOUNT_FAILED "$label ($device)"
        FAILED=$((FAILED + 1))
        continue
    fi

    if ! disk_is_mountpoint "$mount_point"; then
        echo "  mount reported success but $mount_point does not verify"
        add_issue STORAGE_VERIFY_FAILED "$label ($mount_point)"
        FAILED=$((FAILED + 1))
        continue
    fi

    echo "  mounted and verified"
    MOUNTED=$((MOUNTED + 1))
    [ "$is_dest" = "1" ] && DEST_OK=1
done

# -----------------------------------------------------------------------------
# Outcome: only the destination disk can make this module FAILED (D-61).
# -----------------------------------------------------------------------------
echo
echo "mounted=$MOUNTED failed=$FAILED fsck_warnings=$WARNED"

if [ "$DEST_OK" = "0" ]; then
    add_issue STORAGE_DEST_UNAVAILABLE "$DEST_MOUNT"
    emit STORAGE_DEST_UNAVAILABLE \
        "Backup destination storage $DEST_MOUNT is unavailable; the snapshot cannot run"
    echo "storage FAILED: destination storage unavailable"
    exit 1
fi

if [ "$FAILED" -gt 0 ]; then
    emit STORAGE_MOUNT_FAILED \
        "$FAILED non-destination storage(s) unavailable; backup continues"
    echo "storage WARNING: $FAILED non-destination storage(s) unavailable"
    exit 2
fi

if [ "$WARNED" -gt 0 ]; then
    emit "$FSCK_PRIMARY" \
        "All storages mounted, but fsck reported findings on $WARNED disk(s)"
    echo "storage WARNING: fsck findings on $WARNED disk(s)"
    exit 2
fi

emit "" "Mounted $MOUNTED storage(s) cleanly"
echo "storage SUCCESS"
exit 0
