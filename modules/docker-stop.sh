#!/bin/bash
# =============================================================================
# docker-stop.sh - Capture running containers and stop them (DOCK-01, DOCK-02)
# =============================================================================
#
# Runs immediately before the snapshot. Writes the capture state BEFORE
# stopping anything, so a crash in between still leaves a recoverable record.
#
# Exit codes follow the runner's module contract:
#   0 = SUCCESS, 2 = WARNING. This module never returns FAILED (D-44): a stop
#   problem must not cost the day's backup, so every degraded outcome is a
#   WARNING, which the dependency rules treat as satisfied and therefore lets
#   the snapshot proceed. Affected containers are named individually in
#   $MODULE_ISSUES_FILE so the report says exactly what happened.
# =============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/docker.sh"

report() { # report <reason_code> <summary>
    if [ -n "$1" ] && [ -n "${MODULE_REASON_FILE:-}" ]; then
        printf '%s\n' "$1" > "$MODULE_REASON_FILE"
    fi
    if [ -n "${MODULE_SUMMARY_FILE:-}" ]; then
        printf '%s\n' "$2" > "$MODULE_SUMMARY_FILE"
    fi
    return 0
}

write_issues() { # write_issues  (reads "code<TAB>context" lines from a file)
    local src="$1"
    if [ -n "${MODULE_ISSUES_FILE:-}" ] && [ -s "$src" ]; then
        docker_issues_json < "$src" > "$MODULE_ISSUES_FILE"
    fi
    return 0
}

RUN_ID="${BACKUP_RUN_ID:-unknown}"
RUN_DIR="${BACKUP_RUN_DIR:-}"

ISSUES=$(mktemp)
trap 'rm -f "$ISSUES"' EXIT

# -----------------------------------------------------------------------------
# 1. Daemon probe. Unreachable means nothing is running (D-38).
# -----------------------------------------------------------------------------
if ! docker_daemon_available; then
    echo "Docker daemon is not reachable; treating as nothing running"
    printf '' | docker_write_state "$RUN_ID" "$RUN_DIR" || true
    report DOCKER_DAEMON_UNAVAILABLE \
        "Docker daemon unreachable; nothing captured or stopped, backup continues"
    exit 2
fi

# -----------------------------------------------------------------------------
# 2. Capture, then persist before touching anything (DOCK-01).
# -----------------------------------------------------------------------------
CAPTURED=$(mktemp)
trap 'rm -f "$ISSUES" "$CAPTURED"' EXIT

if ! docker_capture_running > "$CAPTURED"; then
    report DOCKER_CAPTURE_FAILED "Could not capture the list of running containers"
    exit 2
fi

CONTAINER_COUNT=$(grep -c . "$CAPTURED" || true)
echo "Captured $CONTAINER_COUNT running container(s)"

if ! docker_write_state "$RUN_ID" "$RUN_DIR" < "$CAPTURED"; then
    report DOCKER_CAPTURE_FAILED "Could not persist the container capture state"
    exit 2
fi
echo "Capture state written to $DOCKER_STATE_FILE"

if [ "$CONTAINER_COUNT" -eq 0 ]; then
    report DOCKER_NO_CONTAINERS_RUNNING "No containers were running; nothing to stop"
    exit 0
fi

# -----------------------------------------------------------------------------
# 3. Stop everything captured in one parallel call (D-30, DOCK-02).
# -----------------------------------------------------------------------------
declare -a IDS=()
declare -A NAME_OF=()
while IFS=$'\t' read -r id name; do
    [ -n "$id" ] || continue
    IDS+=("$id")
    NAME_OF["$id"]="${name:-$id}"
done < "$CAPTURED"

echo "Stopping ${#IDS[@]} container(s) with a ${DOCKER_STOP_TIMEOUT}s grace period"
docker_stop_ids "${IDS[@]}"

# -----------------------------------------------------------------------------
# 4. Verify individually and escalate to kill only where needed (D-31).
# -----------------------------------------------------------------------------
KILLED=0
STILL_RUNNING=0
MISSING=0

for id in "${IDS[@]}"; do
    name="${NAME_OF[$id]}"

    if ! docker_container_exists "$id"; then
        echo "Container $name ($id) no longer exists"
        printf 'DOCKER_CONTAINER_MISSING\t%s\n' "$name" >> "$ISSUES"
        MISSING=$((MISSING + 1))
        continue
    fi

    if ! docker_container_running "$id"; then
        continue
    fi

    echo "Container $name ($id) ignored stop; escalating to kill"
    docker_kill_id "$id"

    if docker_container_running "$id"; then
        echo "Container $name ($id) is STILL RUNNING after kill"
        printf 'DOCKER_STOP_STILL_RUNNING\t%s\n' "$name" >> "$ISSUES"
        STILL_RUNNING=$((STILL_RUNNING + 1))
    else
        printf 'DOCKER_STOP_ESCALATED_TO_KILL\t%s\n' "$name" >> "$ISSUES"
        KILLED=$((KILLED + 1))
    fi
done

write_issues "$ISSUES"

# -----------------------------------------------------------------------------
# 5. Outcome. Never FAILED (D-44). Most severe condition wins the primary
#    reason code; the rest stay visible as issue items (D-11).
# -----------------------------------------------------------------------------
if [ "$STILL_RUNNING" -gt 0 ]; then
    report DOCKER_STOP_STILL_RUNNING \
        "$STILL_RUNNING container(s) still running after kill; snapshot proceeds and may be inconsistent for them"
    exit 2
fi

if [ "$KILLED" -gt 0 ]; then
    report DOCKER_STOP_ESCALATED_TO_KILL \
        "$KILLED container(s) did not stop gracefully and had to be killed"
    exit 2
fi

if [ "$MISSING" -gt 0 ]; then
    report DOCKER_CONTAINER_MISSING \
        "$MISSING captured container(s) disappeared while stopping"
    exit 2
fi

report "" "Stopped ${#IDS[@]} container(s) cleanly"
exit 0
