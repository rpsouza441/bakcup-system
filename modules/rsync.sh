#!/bin/bash
# =============================================================================
# rsync.sh - The local snapshot (LOCAL-04, LOCAL-05)
# =============================================================================
#
# Replaces services/rsync-backup.sh. Four V2 behaviours are deliberately gone:
#
#   1. `grep -qi "error\|failed"` over the transfer log, which reported failure
#      for ordinary filenames such as error.log. Outcome now comes from the real
#      exit code plus rsync's own diagnostic lines (D-53), and those lines also
#      tell us *which* files failed (D-55) - the point being that the error log
#      says something specific rather than "possible errors".
#   2. `--progress`, which bloated the log in a non-interactive service (D-56).
#   3. The emergency `rm -rf` of old backups: this module never deletes (D-57).
#   4. `--ignore-errors`, which disabled rsync's own interlock against carrying
#      out deletions when I/O errors occurred (D-75).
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

RSYNC_MAX_ISSUE_FILES="${RSYNC_MAX_ISSUE_FILES:-50}"

ISSUES=$(mktemp)
STDERR_FILE=$(mktemp)
STATS_FILE=$(mktemp)
trap 'rm -f "$ISSUES" "$STDERR_FILE" "$STATS_FILE"' EXIT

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

DATA_SOURCE="${DATA_SOURCE:-}"
DATA_DEST="${DATA_DEST:-}"

# -----------------------------------------------------------------------------
# Guards
#
# The destination mount check is the important one. Writing into an unmounted
# mount point silently fills the root filesystem, which is a considerably worse
# outcome than a missed backup. storage already checks this; the duplication is
# deliberate because the cost of being wrong is high and the check is free.
# -----------------------------------------------------------------------------
if [ -z "$DATA_SOURCE" ] || ! disk_path_readable "$DATA_SOURCE"; then
    echo "Source $DATA_SOURCE does not exist or is not readable"
    add_issue RSYNC_SOURCE_MISSING "$DATA_SOURCE"
    emit RSYNC_SOURCE_MISSING "Source path unusable; no snapshot taken"
    exit 1
fi

if [ -z "$DATA_DEST" ] || ! disk_dest_on_mounted_storage "$DATA_DEST"; then
    echo "Destination $DATA_DEST is not on mounted storage; refusing to write"
    add_issue RSYNC_DEST_NOT_MOUNTED "$DATA_DEST"
    emit RSYNC_DEST_NOT_MOUNTED \
        "Destination is not on mounted storage; refused to write to avoid filling the root filesystem"
    exit 1
fi

mkdir -p "$DATA_DEST"

# -----------------------------------------------------------------------------
# Paths
# -----------------------------------------------------------------------------
SNAPSHOT_DIR="${DATA_DEST}/Atual"
# Dated rather than day-of-month, so a restore does not have to guess the month
# (D-65).
BACKUP_DIR="${DATA_DEST}/$(date +%F)"

TRANSFER_LOG=""
if [ -n "${BACKUP_RUN_LOG_DIR:-}" ] && [ -d "${BACKUP_RUN_LOG_DIR}/modules" ]; then
    TRANSFER_LOG="${BACKUP_RUN_LOG_DIR}/modules/rsync-transfer.log"
else
    TRANSFER_LOG="${DATA_DEST}/.rsync-transfer.log"
fi

EXCLUDE_FILE="${RSYNC_EXCLUDE_FILE:-}"

# -----------------------------------------------------------------------------
# Options
# -----------------------------------------------------------------------------
declare -a OPTS=(
    -a --no-o --no-g
    --delete --delete-excluded --force
    --backup --backup-dir="$BACKUP_DIR"
    --stats
    --log-file="$TRANSFER_LOG"
)

if [ -n "$EXCLUDE_FILE" ] && [ -f "$EXCLUDE_FILE" ]; then
    OPTS+=(--exclude-from="$EXCLUDE_FILE")
    echo "Using exclude file $EXCLUDE_FILE"
elif [ -n "$EXCLUDE_FILE" ]; then
    echo "Exclude file $EXCLUDE_FILE not found; refusing to run without configured exclusions"
    add_issue RSYNC_EXCLUDE_MISSING "$EXCLUDE_FILE"
    emit RSYNC_EXCLUDE_MISSING "Configured rsync exclude file is missing; snapshot not started"
    exit 1
fi

echo "Source:      $DATA_SOURCE"
echo "Snapshot:    $SNAPSHOT_DIR"
echo "Backup dir:  $BACKUP_DIR"
echo "Transfer log: $TRANSFER_LOG"
echo

# -----------------------------------------------------------------------------
# Run
# -----------------------------------------------------------------------------
exit_code=0
rsync "${OPTS[@]}" "$DATA_SOURCE/" "$SNAPSHOT_DIR" \
    > "$STATS_FILE" 2> "$STDERR_FILE" || exit_code=$?

# Both streams belong in the module log, in full.
cat "$STATS_FILE"
if [ -s "$STDERR_FILE" ]; then
    echo "--- rsync stderr ---"
    cat "$STDERR_FILE" >&2
    cat "$STDERR_FILE"
fi

echo
echo "rsync exit code: $exit_code"

# -----------------------------------------------------------------------------
# Which files actually failed
#
# rsync's own messages are identifiable by their `rsync:` prefix and carry the
# offending path in double quotes. Only those lines are inspected - never
# arbitrary text from the transfer log, which is what made V2 flag a file
# merely named error.log as a failure.
# -----------------------------------------------------------------------------
FAILED_FILES=$(grep -E '^rsync: ' "$STDERR_FILE" 2>/dev/null \
    | grep -oE '"[^"]+"' | tr -d '"' | sort -u || true)

file_error_count=0
if [ -n "$FAILED_FILES" ]; then
    file_error_count=$(printf '%s\n' "$FAILED_FILES" | grep -c . || true)
    echo "rsync reported errors for $file_error_count file(s)"

    recorded=0
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        if [ "$recorded" -ge "$RSYNC_MAX_ISSUE_FILES" ]; then
            add_issue RSYNC_ISSUES_TRUNCATED \
                "$((file_error_count - recorded)) further file(s) not listed individually"
            break
        fi
        add_issue RSYNC_FILE_ERROR "$path"
        recorded=$((recorded + 1))
    done <<< "$FAILED_FILES"
fi

# -----------------------------------------------------------------------------
# Statistics from the --stats block, not from counting log lines
# -----------------------------------------------------------------------------
stat_value() { # stat_value <label regex>
    grep -E "^$1" "$STATS_FILE" 2>/dev/null \
        | head -1 | sed -E 's/[^:]*:[[:space:]]*//' | tr -d ',' \
        | awk '{print $1}'
}

files_total=$(stat_value 'Number of files')
files_created=$(stat_value 'Number of created files')
files_deleted=$(stat_value 'Number of deleted files')
files_transferred=$(stat_value 'Number of regular files transferred')
bytes_sent=$(stat_value 'Total bytes sent')
total_size=$(stat_value 'Total file size')

if [ -z "$files_total" ]; then
    add_issue RSYNC_STATS_UNPARSEABLE "no statistics block in rsync output"
fi

echo "stats: total=${files_total:-?} created=${files_created:-?} deleted=${files_deleted:-?} transferred=${files_transferred:-?} bytes_sent=${bytes_sent:-?}"

if [ -n "${MODULE_METRICS_FILE:-}" ]; then
    jq -n \
        --arg files_total "${files_total:-}" \
        --arg files_created "${files_created:-}" \
        --arg files_deleted "${files_deleted:-}" \
        --arg files_transferred "${files_transferred:-}" \
        --arg bytes_sent "${bytes_sent:-}" \
        --arg total_size "${total_size:-}" \
        --arg exit_code "$exit_code" \
        --arg snapshot_dir "$SNAPSHOT_DIR" \
        --arg backup_dir "$BACKUP_DIR" \
        '{files_total: $files_total, files_created: $files_created,
          files_deleted: $files_deleted, files_transferred: $files_transferred,
          bytes_sent: $bytes_sent, total_size: $total_size,
          rsync_exit_code: $exit_code,
          snapshot_dir: $snapshot_dir, backup_dir: $backup_dir}' \
        > "$MODULE_METRICS_FILE"
fi

# -----------------------------------------------------------------------------
# Outcome from the real exit code (D-54)
# -----------------------------------------------------------------------------
case "$exit_code" in
    0)
        emit "" "Snapshot completed; ${files_transferred:-0} file(s) transferred"
        echo "rsync SUCCESS"
        exit 0
        ;;
    24)
        # Entirely normal on a live filesystem: files disappeared between the
        # file list being built and the transfer reaching them.
        add_issue RSYNC_SOURCE_VANISHED "$file_error_count file(s) vanished during transfer"
        emit RSYNC_SOURCE_VANISHED \
            "Snapshot completed; some source files vanished during transfer (exit 24)"
        echo "rsync WARNING: vanished source files"
        exit 2
        ;;
    23)
        add_issue RSYNC_PARTIAL_TRANSFER "$file_error_count file(s) could not be transferred"
        emit RSYNC_PARTIAL_TRANSFER \
            "Partial transfer (exit 23): $file_error_count file(s) failed; snapshot is usable but incomplete"
        echo "rsync WARNING: partial transfer"
        exit 2
        ;;
    25)
        add_issue RSYNC_MAX_DELETE_REACHED "--max-delete limit stopped deletions"
        emit RSYNC_MAX_DELETE_REACHED "Snapshot completed but the --max-delete limit stopped deletions"
        echo "rsync WARNING: max-delete limit reached"
        exit 2
        ;;
    *)
        add_issue RSYNC_EXIT_NONZERO "exit $exit_code"
        emit RSYNC_EXIT_NONZERO "rsync failed with exit $exit_code; no valid snapshot for this run"
        echo "rsync FAILED: exit $exit_code"
        exit 1
        ;;
esac
