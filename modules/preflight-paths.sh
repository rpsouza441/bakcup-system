#!/bin/bash
# Validate the snapshot destination only after storage had a chance to mount it.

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

emit() {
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

if [ -z "$DATA_DEST" ] || [[ "$DATA_DEST" != /* ]] || [ "$DATA_DEST" = "/" ]; then
    printf 'PREFLIGHT_PATH_INVALID\tDATA_DEST=%s\n' "$DATA_DEST" >> "$ISSUES"
    emit PREFLIGHT_PATH_INVALID "DATA_DEST is not an absolute safe destination"
    echo "preflight-paths FAILED: invalid DATA_DEST"
    exit 1
fi

if ! disk_dest_on_mounted_storage "$DATA_DEST"; then
    printf 'PREFLIGHT_DEST_NOT_MOUNTED\tDATA_DEST=%s\n' "$DATA_DEST" >> "$ISSUES"
    emit PREFLIGHT_DEST_NOT_MOUNTED \
        "DATA_DEST is still on the root filesystem after storage mounting; refusing all snapshot writes"
    echo "preflight-paths FAILED: DATA_DEST is not on mounted storage"
    exit 1
fi

emit "" "DATA_DEST is on mounted storage after the storage phase"
echo "preflight-paths SUCCESS"
exit 0
