#!/bin/bash
# =============================================================================
# cloud.sh - rclone wrappers for upload, verification and remote retention
# =============================================================================
#
# Everything here talks to the remote through the rclone CLI directly, never
# through the VFS mount. The mount stays in place for interactive use, but the
# backup must not depend on it: with `--vfs-cache-mode writes` a copy into the
# mount returns as soon as the data is in the local cache, so V2's success
# report and its follow-up size check both described the cache rather than the
# configured remote (D-83).
#
# All rclone output passes through cloud_redact before reaching a log, because
# rclone can print authenticated URLs carrying tokens (PLANO_BACKUP_V3.md §11).
# =============================================================================

# shellcheck disable=SC2317  # `exit 0` only runs if executed, not sourced
if [ -n "${__BACKUP_CLOUD_LOADED:-}" ]; then
    return 0 2>/dev/null || exit 0
fi
__BACKUP_CLOUD_LOADED=1

RCLONE_REMOTE="${RCLONE_REMOTE:-${ONEDRIVE_REMOTE:-}}"
RCLONE_PATH="${RCLONE_PATH:-${ONEDRIVE_PATH:-SERVER-BACKUP}}"
RCLONE_PARTIAL_DIR="${RCLONE_PARTIAL_DIR:-${ONEDRIVE_PARTIAL_DIR:-.partial}}"
RCLONE_CONFIG_FILE="${RCLONE_CONFIG_FILE:-/root/.config/rclone/rclone.conf}"
UPLOAD_MAX_SECONDS="${UPLOAD_MAX_SECONDS:-14400}"

# -----------------------------------------------------------------------------
# cloud_redact  (filter, stdin -> stdout)
#
# Replaces the values of credential-bearing query parameters. A backup log is
# kept for years and may be attached to a report, so an authenticated URL in it
# is a durable credential leak.
# -----------------------------------------------------------------------------
cloud_redact() {
    sed -E \
        -e 's/([?&](sig|token|access_token|refresh_token|tempauth|X-Amz-Signature|X-Amz-Credential)=)[^&[:space:]]*/\1REDACTED/gI' \
        -e 's/(Authorization: Bearer )[[:alnum:]._-]+/\1REDACTED/gI'
}

# -----------------------------------------------------------------------------
# Remote path builders
# -----------------------------------------------------------------------------
cloud_final_dir() {
    printf '%s%s\n' "$RCLONE_REMOTE" "$RCLONE_PATH"
}

cloud_partial_dir() {
    printf '%s%s/%s\n' "$RCLONE_REMOTE" "$RCLONE_PATH" "$RCLONE_PARTIAL_DIR"
}

cloud_final_path() {
    printf '%s%s/%s\n' "$RCLONE_REMOTE" "$RCLONE_PATH" "$1"
}

cloud_partial_path() {
    printf '%s%s/%s/%s\n' "$RCLONE_REMOTE" "$RCLONE_PATH" "$RCLONE_PARTIAL_DIR" "$1"
}

# -----------------------------------------------------------------------------
# cloud_available
#
# Cheap reachability probe. Distinguishes "the remote is down" from "the upload
# failed", which matters because they are reported differently.
# -----------------------------------------------------------------------------
cloud_available() {
    command -v rclone >/dev/null 2>&1 || return 1
    [ -n "$RCLONE_REMOTE" ] || return 1
    rclone lsd "$RCLONE_REMOTE" --max-depth 1 --config "$RCLONE_CONFIG_FILE" \
        >/dev/null 2>&1
}

# -----------------------------------------------------------------------------
# cloud_upload LOCAL_FILE REMOTE_TARGET
#
# Direct `rclone copyto`. The flag set separates a slow transfer from a frozen
# one: --timeout aborts a connection that has moved no data for five minutes,
# while an upload that is merely slow keeps going. The outer `timeout` is only
# a last-resort ceiling so a stuck run cannot last forever (D-84).
#
# Returns 124 on hitting the ceiling, which callers map to a timeout reason.
# -----------------------------------------------------------------------------
cloud_upload() {
    local local_file="$1"
    local remote_target="$2"

    timeout "$UPLOAD_MAX_SECONDS" \
        rclone copyto "$local_file" "$remote_target" \
            --config "$RCLONE_CONFIG_FILE" \
            --contimeout 60s \
            --timeout 300s \
            --retries 3 \
            --low-level-retries 10 \
            --stats 5m \
            --stats-log-level NOTICE \
        2>&1 | cloud_redact
    return "${PIPESTATUS[0]}"
}

# -----------------------------------------------------------------------------
# cloud_stat_json REMOTE_PATH
#
# Echoes the rclone lsjson entry for a single remote object, including whatever
# hashes the backend reports.
# -----------------------------------------------------------------------------
cloud_stat_json() {
    rclone lsjson --hash "$1" --config "$RCLONE_CONFIG_FILE" 2>/dev/null \
        | jq -c '.[0] // empty'
}

# -----------------------------------------------------------------------------
# cloud_remote_size REMOTE_PATH
# -----------------------------------------------------------------------------
cloud_remote_size() {
    cloud_stat_json "$1" | jq -r '.Size // empty'
}

# -----------------------------------------------------------------------------
# cloud_remote_hashes REMOTE_PATH
#
# Echoes the Hashes object as JSON. The algorithm is deliberately not assumed:
# Backends expose different hash algorithms, so whatever is reported is
# recorded as-is (D-86).
# -----------------------------------------------------------------------------
cloud_remote_hashes() {
    cloud_stat_json "$1" | jq -c '.Hashes // {}'
}

# -----------------------------------------------------------------------------
# cloud_promote PARTIAL_PATH FINAL_PATH
#
# Renames a verified object to its final name. This is what establishes the
# invariant retention depends on: a remote file bearing the final name has
# passed verification (D-88).
# -----------------------------------------------------------------------------
cloud_promote() {
    rclone moveto "$1" "$2" --config "$RCLONE_CONFIG_FILE" 2>&1 | cloud_redact
    return "${PIPESTATUS[0]}"
}

# -----------------------------------------------------------------------------
# cloud_delete REMOTE_PATH
# -----------------------------------------------------------------------------
cloud_delete() {
    rclone delete "$1" --config "$RCLONE_CONFIG_FILE" 2>&1 | cloud_redact
    return "${PIPESTATUS[0]}"
}

# -----------------------------------------------------------------------------
# cloud_list_json REMOTE_DIR
#
# Echoes a JSON array of the objects in a remote directory, or an empty array
# when the directory does not exist. Retention needs "no partials yet" and
# "cannot reach the remote" to be different things, so the caller checks
# cloud_available separately rather than inferring it from an empty list.
# -----------------------------------------------------------------------------
cloud_list_json() {
    rclone lsjson "$1" --config "$RCLONE_CONFIG_FILE" 2>/dev/null \
        | jq -c '. // []' || printf '[]\n'
}

# -----------------------------------------------------------------------------
# cloud_deep_verify LOCAL_FILE REMOTE_PATH
#
# Opt-in independent hash comparison. Reads the hash type the remote reported
# and recomputes that same hash over the local file, rather than using
# `rclone check`, which compares directory trees rather than single objects.
#
# Off by default: it re-reads the whole archive to confirm what rclone already
# verified at the end of the transfer, and that read lands on the degraded
# destination disk (D-87).
#
# Returns 0 when the hashes match, 1 when they differ, 2 when no comparable
# hash is available - which is not a failure, just an absent capability.
# -----------------------------------------------------------------------------
cloud_deep_verify() {
    local local_file="$1"
    local remote_path="$2"
    local hashes hash_type remote_hash local_hash candidate

    hashes=$(cloud_remote_hashes "$remote_path")

    # Pick the strongest hash on offer rather than whichever happens to be
    # first. A backend may advertise several: a local remote reports crc32
    # through whirlpool, and taking the first key alphabetically would verify
    # a multi-gigabyte archive with a 32-bit checksum.
    hash_type=""
    for candidate in sha256 whirlpool sha1 quickxor QuickXorHash md5 crc32; do
        if printf '%s' "$hashes" | jq -e --arg k "$candidate" 'has($k)' >/dev/null 2>&1; then
            hash_type="$candidate"
            break
        fi
    done
    # Fall back to whatever is there if the backend uses a name we do not rank.
    [ -n "$hash_type" ] || hash_type=$(printf '%s' "$hashes" | jq -r 'keys[0] // empty')

    if [ -z "$hash_type" ]; then
        echo "deep verify: the remote reported no hash; skipping comparison"
        return 2
    fi

    remote_hash=$(printf '%s' "$hashes" | jq -r --arg k "$hash_type" '.[$k] // empty')
    local_hash=$(rclone hashsum "$hash_type" "$local_file" \
        --config "$RCLONE_CONFIG_FILE" 2>/dev/null | awk '{print $1}')

    if [ -z "$local_hash" ]; then
        echo "deep verify: rclone cannot compute $hash_type locally; skipping comparison"
        return 2
    fi

    if [ "$local_hash" = "$remote_hash" ]; then
        echo "deep verify: $hash_type matches"
        return 0
    fi

    echo "deep verify: $hash_type differs (local $local_hash, remote $remote_hash)"
    return 1
}
