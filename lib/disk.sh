#!/bin/bash
# =============================================================================
# disk.sh - Bounded disk inspection helpers (Phase 3)
# =============================================================================
#
# Every call here is cheap and time-bounded on purpose. V2 measured free space
# by running `du -sk` over the entire source tree with no timeout, which is
# slow and is the shape of call that previously hung the report generator
# (D-62). Free space comes from `df`, which is instantaneous, and no helper in
# the backup path walks a directory tree.
# =============================================================================

# shellcheck disable=SC2317  # `exit 0` only runs if executed, not sourced
if [ -n "${__BACKUP_DISK_LOADED:-}" ]; then
    return 0 2>/dev/null || exit 0
fi
__BACKUP_DISK_LOADED=1

DISK_CMD_TIMEOUT="${DISK_CMD_TIMEOUT:-15}"

# -----------------------------------------------------------------------------
# disk_free_gb PATH
#
# Echoes available space in whole GiB for the filesystem holding PATH.
# Returns 1 if it could not be determined.
# -----------------------------------------------------------------------------
disk_free_gb() {
    local path="$1"
    local kb

    kb=$(timeout "$DISK_CMD_TIMEOUT" df -Pk "$path" 2>/dev/null | awk 'NR==2 {print $4}')
    if [ -z "$kb" ]; then
        return 1
    fi

    printf '%s\n' "$((kb / 1024 / 1024))"
}

# -----------------------------------------------------------------------------
# disk_is_mountpoint PATH
#
# True when PATH is itself a mount point.
# -----------------------------------------------------------------------------
disk_is_mountpoint() {
    timeout "$DISK_CMD_TIMEOUT" mountpoint -q "$1" 2>/dev/null
}

# Echoes the first mount target using DEVICE as its source. This guard prevents
# fsck from touching a filesystem mounted somewhere other than its configured
# mountpoint.
disk_device_mountpoint() {
    local device="$1"
    timeout "$DISK_CMD_TIMEOUT" findmnt -rn -S "$device" -o TARGET 2>/dev/null \
        | head -n 1
}

# -----------------------------------------------------------------------------
# disk_mount_of PATH
#
# Echoes the mount point of the filesystem that PATH lives on. Used to check
# the destination is on real mounted storage rather than on the root
# filesystem: writing into an unmounted mount point silently fills the root
# disk, which is worse than a missed backup.
# -----------------------------------------------------------------------------
disk_mount_of() {
    local path="$1"
    timeout "$DISK_CMD_TIMEOUT" df -P "$path" 2>/dev/null | awk 'NR==2 {print $6}'
}

# -----------------------------------------------------------------------------
# disk_dest_on_mounted_storage PATH
#
# True when PATH resolves to a filesystem other than "/". The nearest existing
# ancestor is used, so it works before the destination directory is created.
# -----------------------------------------------------------------------------
disk_dest_on_mounted_storage() {
    local path="$1"
    local probe="$path"
    local mount

    while [ -n "$probe" ] && [ ! -e "$probe" ]; do
        probe=$(dirname "$probe")
        [ "$probe" = "/" ] && break
    done

    mount=$(disk_mount_of "$probe")
    [ -n "$mount" ] && [ "$mount" != "/" ]
}

# -----------------------------------------------------------------------------
# disk_path_readable PATH
# -----------------------------------------------------------------------------
disk_path_readable() {
    local path="$1"
    [ -e "$path" ] || return 1
    timeout "$DISK_CMD_TIMEOUT" ls "$path" >/dev/null 2>&1
}
