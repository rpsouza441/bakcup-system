#!/bin/bash
# =============================================================================
# preflight.sh - Validate tools, config, paths and clock (LOCAL-03)
# =============================================================================
#
# Everything else in the pipeline depends on this module, so a FAILED here
# skips storage, the snapshot and (from Phase 4) the artifacts, while Docker
# recovery and the report still run.
#
# Exit codes: 0 = SUCCESS, 2 = WARNING, 1 = FAILED.
# =============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/config.sh"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/disk.sh"

ISSUES=$(mktemp)
trap 'rm -f "$ISSUES"' EXIT

add_issue() { # add_issue <code> <context>
    printf '%s\t%s\n' "$1" "$2" >> "$ISSUES"
}

FAILURES=0
WARNINGS=0
PRIMARY_REASON=""

fail() { # fail <code> <context>
    add_issue "$1" "$2"
    FAILURES=$((FAILURES + 1))
    [ -z "$PRIMARY_REASON" ] && PRIMARY_REASON="$1"
    echo "FAIL  $1: $2"
}

warn() { # warn <code> <context>
    add_issue "$1" "$2"
    WARNINGS=$((WARNINGS + 1))
    echo "WARN  $1: $2"
}

ok() {
    echo "OK    $1"
}

# -----------------------------------------------------------------------------
# 1. Commands
#
# docker is optional on purpose: docker-stop already treats an unreachable
# daemon as "nothing was running", so duplicating that judgement here would
# block a backup that is otherwise perfectly able to run.
# -----------------------------------------------------------------------------
REQUIRED_COMMANDS="rsync jq flock df mountpoint blkid mount date"
OPTIONAL_COMMANDS="smartctl docker fsck.ext4 timedatectl"

echo "--- commands ---"
for cmd in $REQUIRED_COMMANDS; do
    if command -v "$cmd" >/dev/null 2>&1; then
        ok "$cmd"
    else
        fail PREFLIGHT_COMMAND_MISSING "$cmd"
    fi
done

for cmd in $OPTIONAL_COMMANDS; do
    if command -v "$cmd" >/dev/null 2>&1; then
        ok "$cmd (optional)"
    else
        warn PREFLIGHT_OPTIONAL_COMMAND_MISSING "$cmd"
    fi
done

# -----------------------------------------------------------------------------
# 2. Configuration
# -----------------------------------------------------------------------------
echo "--- configuration ---"
config_load "$SCRIPT_DIR"
config_rc=$?

case "$config_rc" in
    0)
        ok "config loaded from $BACKUP_CONFIG_FILE"
        config_apply_defaults
        while IFS= read -r key; do
            [ -n "$key" ] || continue
            fail PREFLIGHT_CONFIG_INCOMPLETE "$key"
        done < <(config_missing_keys)
        ;;
    2)
        fail PREFLIGHT_CONFIG_UNREADABLE "configuration file could not be sourced"
        ;;
    *)
        fail PREFLIGHT_CONFIG_MISSING "no configuration file found in any known location"
        ;;
esac

# -----------------------------------------------------------------------------
# 3. Paths
# -----------------------------------------------------------------------------
echo "--- paths ---"
if [ -n "${DATA_SOURCE:-}" ]; then
    if disk_path_readable "$DATA_SOURCE"; then
        ok "source $DATA_SOURCE"
    else
        fail PREFLIGHT_PATH_MISSING "DATA_SOURCE=$DATA_SOURCE"
    fi
fi

if [ -n "${DATA_DEST:-}" ]; then
    # A destination that resolves to the root filesystem means the backup disk
    # is not mounted. Writing there would quietly fill the root disk, so it is
    # treated as a failure rather than a warning.
    if disk_dest_on_mounted_storage "$DATA_DEST"; then
        ok "destination $DATA_DEST is on mounted storage"
    else
        fail PREFLIGHT_DEST_NOT_MOUNTED "DATA_DEST=$DATA_DEST resolves to the root filesystem"
    fi
fi

# -----------------------------------------------------------------------------
# 4. Clock
#
# This server has a history of an incorrect RTC. Artifacts must never be named
# with an implausible date, so a clock that cannot be trusted fails preflight.
# -----------------------------------------------------------------------------
echo "--- clock ---"
NTP_WAIT_SECONDS="${NTP_WAIT_SECONDS:-120}"

clock_synced="unknown"
if command -v timedatectl >/dev/null 2>&1; then
    waited=0
    while :; do
        value=$(timedatectl show -p NTPSynchronized --value 2>/dev/null || echo "")
        if [ "$value" = "yes" ]; then
            clock_synced="yes"
            break
        fi
        if [ "$waited" -ge "$NTP_WAIT_SECONDS" ]; then
            clock_synced="no"
            break
        fi
        sleep 1
        waited=$((waited + 1))
    done

    if [ "$clock_synced" = "yes" ]; then
        ok "clock synchronised after ${waited}s"
    else
        fail PREFLIGHT_CLOCK_UNSYNCED "not synchronised after ${NTP_WAIT_SECONDS}s"
    fi
else
    warn PREFLIGHT_OPTIONAL_COMMAND_MISSING "timedatectl; clock sync not verified"
fi

year=$(date +%Y)
if [ "$year" -ge 2025 ] && [ "$year" -le 2100 ]; then
    ok "system date $(date +%F) is plausible"
else
    fail PREFLIGHT_CLOCK_IMPLAUSIBLE "system year is $year"
fi

# -----------------------------------------------------------------------------
# Outcome
# -----------------------------------------------------------------------------
if [ -n "${MODULE_ISSUES_FILE:-}" ] && [ -s "$ISSUES" ]; then
    jq -R -s -c '
        split("\n") | map(select(length > 0)) | map(split("\t"))
        | map({ code: .[0], context: (.[1] // "") })
    ' < "$ISSUES" > "$MODULE_ISSUES_FILE"
fi

emit() { # emit <reason> <summary>
    if [ -n "$1" ] && [ -n "${MODULE_REASON_FILE:-}" ]; then
        printf '%s\n' "$1" > "$MODULE_REASON_FILE"
    fi
    if [ -n "${MODULE_SUMMARY_FILE:-}" ]; then
        printf '%s\n' "$2" > "$MODULE_SUMMARY_FILE"
    fi
}

echo
if [ "$FAILURES" -gt 0 ]; then
    emit "$PRIMARY_REASON" "$FAILURES preflight check(s) failed, $WARNINGS warning(s)"
    echo "preflight FAILED: $FAILURES failure(s), $WARNINGS warning(s)"
    exit 1
fi

if [ "$WARNINGS" -gt 0 ]; then
    emit PREFLIGHT_OPTIONAL_COMMAND_MISSING "All required checks passed with $WARNINGS warning(s)"
    echo "preflight WARNING: $WARNINGS warning(s)"
    exit 2
fi

emit "" "All preflight checks passed"
echo "preflight SUCCESS"
exit 0
