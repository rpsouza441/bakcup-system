#!/bin/bash
# =============================================================================
# retention.sh - Prune local and remote artifacts (OD-03, OD-04)
# =============================================================================
#
# The rule that matters: never remove the most recent backup, locally or
# remotely, whatever its age (OD-03). V2's cleanup had no such notion and could
# in principle leave nothing behind.
#
# Remote pruning relies on the invariant established by the upload module: a
# remote file bearing the final name has passed verification, so a final name is
# sufficient evidence of validity. Staging objects are pruned separately by age
# (OD-04).
#
# Runs whether or not the upload succeeded, because local space has to be
# reclaimed either way. An unreachable remote is a WARNING, not a failure.
#
# Exit codes: 0 = SUCCESS, 2 = WARNING. Never 1 - failing to tidy up must not
# invalidate a backup that was taken successfully.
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

DATA_DEST="${DATA_DEST:-}"
ARCHIVE_DIR="${ARCHIVE_DIR:-$DATA_DEST}"
LOG_DIR="${LOG_DIR:-/var/log/backup-system}"
TAR_RETENTION_DAYS_LOCAL="${TAR_RETENTION_DAYS_LOCAL:-4}"
TAR_RETENTION_DAYS_REMOTE="${TAR_RETENTION_DAYS_REMOTE:-7}"
DAILY_BACKUP_RETENTION="${DAILY_BACKUP_RETENTION:-5}"
CLEANUP_MIN_KEEP_DAILY="${CLEANUP_MIN_KEEP_DAILY:-2}"
LOG_RETENTION_DAYS="${LOG_RETENTION_DAYS:-30}"
PARTIAL_MAX_AGE_HOURS="${PARTIAL_MAX_AGE_HOURS:-24}"

LOCAL_REMOVED=0
REMOTE_REMOVED=0
PARTIAL_REMOVED=0
FAILURES=0
REMOTE_SKIPPED=0

# -----------------------------------------------------------------------------
# Local archives
#
# The glob matches both V2's backup_YYYYMMDD_HHMMSS and V3's
# backup_<host>_YYYY-MM-DDTHH-MM-SS names, so existing files stay managed.
# -----------------------------------------------------------------------------
echo "=== local archives (keep ${TAR_RETENTION_DAYS_LOCAL} days, always keep the newest) ==="

if [ -n "$ARCHIVE_DIR" ] && [ -d "$ARCHIVE_DIR" ]; then
    mapfile -t LOCAL_ARCHIVES < <(find "$ARCHIVE_DIR" -maxdepth 1 -type f \
        \( -name 'backup_*.tar.gz' -o -name 'backup_*.tar.zst' \) \
        -printf '%T@ %p\n' 2>/dev/null | sort -rn | cut -d' ' -f2-)

    echo "found ${#LOCAL_ARCHIVES[@]} archive(s)"

    index=0
    for archive in "${LOCAL_ARCHIVES[@]}"; do
        index=$((index + 1))
        if [ "$index" -eq 1 ]; then
            # Newest first, so this is the one that is never removed.
            echo "keeping newest: $(basename "$archive")"
            add_issue RETENTION_KEPT_LAST_VALID "$(basename "$archive")"
            continue
        fi

        if find "$archive" -mtime "+${TAR_RETENTION_DAYS_LOCAL}" -print -quit \
            2>/dev/null | grep -q .; then
            echo "removing $(basename "$archive")"
            if rm -f "$archive"; then
                add_issue RETENTION_LOCAL_REMOVED "$(basename "$archive")"
                LOCAL_REMOVED=$((LOCAL_REMOVED + 1))
                rm -f "${archive}.manifest.json"
            else
                add_issue RETENTION_REMOVAL_FAILED "$(basename "$archive")"
                FAILURES=$((FAILURES + 1))
            fi
        fi
    done

    # Remains of an interrupted compression, and manifests whose archive is gone.
    while IFS= read -r leftover; do
        [ -n "$leftover" ] || continue
        echo "removing leftover $(basename "$leftover")"
        rm -f "$leftover" && add_issue RETENTION_LOCAL_REMOVED "$(basename "$leftover")"
    done < <(find "$ARCHIVE_DIR" -maxdepth 1 -type f -name '*.inprogress' 2>/dev/null)

    while IFS= read -r manifest; do
        [ -n "$manifest" ] || continue
        archive_for_manifest="${manifest%.manifest.json}"
        if [ ! -f "$archive_for_manifest" ]; then
            echo "removing orphaned manifest $(basename "$manifest")"
            rm -f "$manifest" && add_issue RETENTION_LOCAL_REMOVED "$(basename "$manifest")"
        fi
    done < <(find "$ARCHIVE_DIR" -maxdepth 1 -type f -name '*.manifest.json' 2>/dev/null)
fi

# -----------------------------------------------------------------------------
# Dated incremental folders
#
# Matches Phase 3's YYYY-MM-DD naming and the legacy day-of-month folders that
# already exist on the server, so the rename does not orphan them (D-93).
# Atual is the primary mirror and is never a candidate.
# -----------------------------------------------------------------------------
echo
echo "=== dated incremental folders (keep ${DAILY_BACKUP_RETENTION} days, minimum ${CLEANUP_MIN_KEEP_DAILY}) ==="

if [ -n "$DATA_DEST" ] && [ -d "$DATA_DEST" ]; then
    mapfile -t DAILY_DIRS < <(find "$DATA_DEST" -mindepth 1 -maxdepth 1 -type d \
        -regextype posix-extended \
        \( -regex '.*/[0-9]{4}-[0-9]{2}-[0-9]{2}' -o -regex '.*/[0-9]{1,2}' \) \
        -printf '%T@ %p\n' 2>/dev/null | sort -rn | cut -d' ' -f2-)

    echo "found ${#DAILY_DIRS[@]} dated folder(s)"

    index=0
    for dir in "${DAILY_DIRS[@]}"; do
        index=$((index + 1))
        [ "$(basename "$dir")" = "Atual" ] && continue
        [ "$index" -le "$CLEANUP_MIN_KEEP_DAILY" ] && continue

        if find "$dir" -maxdepth 0 -mtime "+${DAILY_BACKUP_RETENTION}" -print -quit \
            2>/dev/null | grep -q .; then
            echo "removing $(basename "$dir")"
            if rm -rf "$dir"; then
                add_issue RETENTION_LOCAL_REMOVED "$(basename "$dir")"
                LOCAL_REMOVED=$((LOCAL_REMOVED + 1))
            else
                add_issue RETENTION_REMOVAL_FAILED "$(basename "$dir")"
                FAILURES=$((FAILURES + 1))
            fi
        fi
    done
fi

# -----------------------------------------------------------------------------
# Logs
# -----------------------------------------------------------------------------
echo
echo "=== logs (keep ${LOG_RETENTION_DAYS} days) ==="
if [ -d "$LOG_DIR" ]; then
    while IFS= read -r logfile; do
        [ -n "$logfile" ] || continue
        rm -f "$logfile" && LOCAL_REMOVED=$((LOCAL_REMOVED + 1))
    done < <(find "$LOG_DIR" -maxdepth 1 -type f -name '*.log' \
        -mtime "+${LOG_RETENTION_DAYS}" 2>/dev/null)
    echo "done"
fi

# -----------------------------------------------------------------------------
# Remote
# -----------------------------------------------------------------------------
echo
echo "=== remote (keep ${TAR_RETENTION_DAYS_REMOTE} days, always keep the newest) ==="

if ! command -v rclone >/dev/null 2>&1 || ! cloud_available; then
    echo "remote unreachable; skipping remote pruning"
    add_issue RETENTION_REMOTE_UNAVAILABLE "$(cloud_final_dir)"
    REMOTE_SKIPPED=1
else
    now_epoch=$(date +%s)

    # Final-named archives. Promotion implies verification, so a final name is
    # sufficient evidence that the object is a complete backup.
    remote_list=$(cloud_list_json "$(cloud_final_dir)")
    mapfile -t REMOTE_ARCHIVES < <(printf '%s' "$remote_list" | jq -r '
        map(select(.IsDir != true))
        | map(select(.Name | test("^backup_.*\\.tar\\.(gz|zst)$")))
        | sort_by(.ModTime) | reverse | .[] | "\(.ModTime)\t\(.Name)"')

    echo "found ${#REMOTE_ARCHIVES[@]} remote archive(s)"

    index=0
    for entry in "${REMOTE_ARCHIVES[@]}"; do
        index=$((index + 1))
        modtime="${entry%%$'\t'*}"
        name="${entry#*$'\t'}"

        if [ "$index" -eq 1 ]; then
            echo "keeping newest remote: $name"
            add_issue RETENTION_KEPT_LAST_VALID "$name (remote)"
            continue
        fi

        obj_epoch=$(date -d "$modtime" +%s 2>/dev/null || echo "")
        [ -n "$obj_epoch" ] || continue
        age_days=$(( (now_epoch - obj_epoch) / 86400 ))

        if [ "$age_days" -gt "$TAR_RETENTION_DAYS_REMOTE" ]; then
            echo "removing remote $name (${age_days} days old)"
            if cloud_delete "$(cloud_final_path "$name")"; then
                add_issue RETENTION_REMOTE_REMOVED "$name"
                REMOTE_REMOVED=$((REMOTE_REMOVED + 1))
                cloud_delete "$(cloud_final_path "${name}.manifest.json")" >/dev/null 2>&1 || true
            else
                add_issue RETENTION_REMOVAL_FAILED "$name (remote)"
                FAILURES=$((FAILURES + 1))
            fi
        fi
    done

    # Staging objects. These are remains of a run that died mid-upload; the age
    # threshold means a transfer in progress is never touched (OD-04).
    partial_list=$(cloud_list_json "$(cloud_partial_dir)")
    mapfile -t PARTIALS < <(printf '%s' "$partial_list" | jq -r '
        map(select(.IsDir != true)) | .[] | "\(.ModTime)\t\(.Name)"')

    echo "found ${#PARTIALS[@]} staging object(s)"

    for entry in "${PARTIALS[@]}"; do
        modtime="${entry%%$'\t'*}"
        name="${entry#*$'\t'}"
        obj_epoch=$(date -d "$modtime" +%s 2>/dev/null || echo "")
        [ -n "$obj_epoch" ] || continue
        age_hours=$(( (now_epoch - obj_epoch) / 3600 ))

        if [ "$age_hours" -ge "$PARTIAL_MAX_AGE_HOURS" ]; then
            echo "removing stale staging object $name (${age_hours}h old)"
            if cloud_delete "$(cloud_partial_path "$name")"; then
                add_issue RETENTION_PARTIAL_REMOVED "$name"
                PARTIAL_REMOVED=$((PARTIAL_REMOVED + 1))
            else
                add_issue RETENTION_REMOVAL_FAILED "$name (staging)"
                FAILURES=$((FAILURES + 1))
            fi
        else
            echo "keeping recent staging object $name (${age_hours}h old)"
        fi
    done
fi

# -----------------------------------------------------------------------------
# Report
# -----------------------------------------------------------------------------
echo
echo "local_removed=$LOCAL_REMOVED remote_removed=$REMOTE_REMOVED partials_removed=$PARTIAL_REMOVED failures=$FAILURES"

if [ -n "${MODULE_METRICS_FILE:-}" ]; then
    jq -n \
        --arg local_removed "$LOCAL_REMOVED" \
        --arg remote_removed "$REMOTE_REMOVED" \
        --arg partials_removed "$PARTIAL_REMOVED" \
        --arg removal_failures "$FAILURES" \
        --arg remote_pruned "$([ "$REMOTE_SKIPPED" = "1" ] && echo no || echo yes)" \
        '{local_removed: $local_removed, remote_removed: $remote_removed,
          partials_removed: $partials_removed, removal_failures: $removal_failures,
          remote_pruned: $remote_pruned}' \
        > "$MODULE_METRICS_FILE"
fi

if [ "$REMOTE_SKIPPED" = "1" ]; then
    emit RETENTION_REMOTE_UNAVAILABLE \
        "Pruned $LOCAL_REMOVED local item(s); remote pruning skipped, remote unreachable"
    exit 2
fi

if [ "$FAILURES" -gt 0 ]; then
    emit RETENTION_REMOVAL_FAILED \
        "$FAILURES artifact(s) could not be removed; $LOCAL_REMOVED local and $REMOTE_REMOVED remote were"
    exit 2
fi

emit "" "Pruned $LOCAL_REMOVED local, $REMOTE_REMOVED remote and $PARTIAL_REMOVED staging item(s)"
exit 0
