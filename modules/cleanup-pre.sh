#!/bin/bash
# =============================================================================
# cleanup-pre.sh - Preventive, space-driven cleanup before the snapshot
# =============================================================================
#
# This exists to take the emergency deletion out of the rsync module, where V2
# ran `find ... -mtime +3 -exec rm -rf {}` mid-transfer with no guarantee that
# any valid backup survived (D-64).
#
# Guardrails, in order of importance:
#   - $DATA_DEST/Atual is NEVER touched. It is the primary mirror and the
#     restore path; deleting it to make room would defeat the purpose.
#   - At least $CLEANUP_MIN_KEEP_DAILY dated folders always remain.
#   - Only dated incremental folders are ever candidates.
#   - Every removal is recorded (PLANO_BACKUP_V3.md section 8.3).
#
# Being unable to free enough space is a WARNING, not a failure: the snapshot
# should still be attempted and report honestly, because refusing to try would
# guarantee no backup at all.
#
# Exit codes: 0 = SUCCESS, 2 = WARNING. Never 1.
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
MIN_FREE_GB="${MIN_FREE_GB:-50}"
CLEANUP_MIN_KEEP_DAILY="${CLEANUP_MIN_KEEP_DAILY:-2}"

if [ -z "$DATA_DEST" ] || [ ! -d "$DATA_DEST" ]; then
    echo "DATA_DEST is not a usable directory; nothing to clean"
    emit "" "No destination directory to clean"
    exit 0
fi

free_gb=$(disk_free_gb "$DATA_DEST") || free_gb=""
if [ -z "$free_gb" ]; then
    echo "Could not determine free space on $DATA_DEST"
    add_issue CLEANUP_STILL_LOW_SPACE "free space could not be determined"
    emit CLEANUP_STILL_LOW_SPACE "Free space on $DATA_DEST could not be determined"
    exit 2
fi

echo "Free space on $DATA_DEST: ${free_gb}GB (threshold ${MIN_FREE_GB}GB)"

if [ "$free_gb" -ge "$MIN_FREE_GB" ]; then
    emit "" "Free space ${free_gb}GB is above the ${MIN_FREE_GB}GB threshold; nothing removed"
    echo "cleanup-pre SUCCESS: nothing to do"
    exit 0
fi

# -----------------------------------------------------------------------------
# Candidate folders: dated incrementals only.
#
# Both naming schemes are matched: the YYYY-MM-DD folders this version creates
# (D-65) and the legacy day-of-month folders that already exist on the server,
# so the transition does not leave the old ones unmanaged (D-66).
# -----------------------------------------------------------------------------
declare -a CANDIDATES=()
while IFS= read -r dir; do
    [ -n "$dir" ] || continue
    CANDIDATES+=("$dir")
done < <(find "$DATA_DEST" -mindepth 1 -maxdepth 1 -type d \
    -regextype posix-extended \
    \( -regex '.*/[0-9]{4}-[0-9]{2}-[0-9]{2}' -o -regex '.*/[0-9]{1,2}' \) \
    -printf '%T@ %p\n' 2>/dev/null | sort -n | cut -d' ' -f2-)

echo "Found ${#CANDIDATES[@]} dated incremental folder(s), oldest first"

if [ "${#CANDIDATES[@]}" -le "$CLEANUP_MIN_KEEP_DAILY" ]; then
    echo "Only ${#CANDIDATES[@]} folder(s) exist and at least $CLEANUP_MIN_KEEP_DAILY must be kept"
    add_issue CLEANUP_NOTHING_REMOVABLE \
        "${#CANDIDATES[@]} folder(s) present, minimum keep is $CLEANUP_MIN_KEEP_DAILY"
    emit CLEANUP_NOTHING_REMOVABLE \
        "Space is low (${free_gb}GB) but nothing may safely be removed"
    echo "cleanup-pre WARNING: nothing removable"
    exit 2
fi

removable=$(( ${#CANDIDATES[@]} - CLEANUP_MIN_KEEP_DAILY ))
removed=0

for dir in "${CANDIDATES[@]}"; do
    [ "$removed" -ge "$removable" ] && break

    # Belt and braces: never the primary mirror, whatever the pattern matched.
    if [ "$(basename "$dir")" = "Atual" ]; then
        continue
    fi

    echo "Removing $dir"
    if rm -rf "$dir"; then
        add_issue CLEANUP_REMOVED_DAILY "$(basename "$dir")"
        removed=$((removed + 1))
    else
        echo "  removal failed"
        add_issue CLEANUP_NOTHING_REMOVABLE "$(basename "$dir") could not be removed"
    fi

    free_gb=$(disk_free_gb "$DATA_DEST") || free_gb=0
    echo "  free space now ${free_gb}GB"
    if [ "$free_gb" -ge "$MIN_FREE_GB" ]; then
        break
    fi
done

echo
echo "removed=$removed free_gb=$free_gb threshold=$MIN_FREE_GB"

if [ "$free_gb" -ge "$MIN_FREE_GB" ]; then
    add_issue CLEANUP_FREED_SPACE "removed $removed folder(s), now ${free_gb}GB free"
    emit CLEANUP_FREED_SPACE "Removed $removed old folder(s) to reach ${free_gb}GB free"
    echo "cleanup-pre SUCCESS"
    exit 0
fi

add_issue CLEANUP_STILL_LOW_SPACE "${free_gb}GB free after removing $removed folder(s)"
emit CLEANUP_STILL_LOW_SPACE \
    "Still ${free_gb}GB free after removing $removed folder(s); snapshot will be attempted anyway"
echo "cleanup-pre WARNING: still below threshold"
exit 2
