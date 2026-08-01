#!/bin/bash
# =============================================================================
# docker.sh - Container capture, stop, and restore helpers (Phase 2)
# =============================================================================
#
# Implements the Docker safety contract:
#   - capture the set of containers running before anything is stopped (DOCK-01)
#   - stop only that set (DOCK-02)
#   - restore only that set, so containers that were already stopped stay
#     stopped (DOCK-03)
#   - record per-container outcomes without letting one container block the
#     others (DOCK-06)
#
# Capture state is written to two places (D-27):
#   /run/backup-system/docker-running.list   operational, read by ExecStopPost
#   <run_dir>/docker-captured.json           durable, for reporting/post-mortem
# Both use the same JSON schema. The `.list` name is kept because it is the
# path documented in PLANO_BACKUP_V3.md section 5.2 and used on the
# ExecStopPost command line.
#
# Requires: jq, docker. Sourced after lib/logging.sh and lib/state.sh.
# =============================================================================

# shellcheck disable=SC2317  # `exit 0` only runs if executed, not sourced
if [ -n "${__BACKUP_DOCKER_LOADED:-}" ]; then
    return 0 2>/dev/null || exit 0
fi
__BACKUP_DOCKER_LOADED=1

BACKUP_RUNTIME_DIR="${BACKUP_RUNTIME_DIR:-/run/backup-system}"
DOCKER_STATE_FILE="${DOCKER_STATE_FILE:-${BACKUP_RUNTIME_DIR}/docker-running.list}"

# Tunables (documented in config/backup.conf.example).
DOCKER_STOP_TIMEOUT="${DOCKER_STOP_TIMEOUT:-10}"
DOCKER_START_SETTLE_SECONDS="${DOCKER_START_SETTLE_SECONDS:-10}"
DOCKER_RESTORE_ATTEMPTS="${DOCKER_RESTORE_ATTEMPTS:-3}"
DOCKER_RESTORE_BACKOFF="${DOCKER_RESTORE_BACKOFF:-5 15 30}"

_docker_iso8601_now() {
    date +"%Y-%m-%dT%H:%M:%S%:z" 2>/dev/null || date +"%Y-%m-%dT%H:%M:%S%z"
}

# -----------------------------------------------------------------------------
# docker_daemon_available
#
# Returns 0 when the daemon answers. An unreachable daemon is not an error in
# this system: it means nothing is running, so there is nothing to stop and
# nothing to restore (D-38).
# -----------------------------------------------------------------------------
docker_daemon_available() {
    command -v docker >/dev/null 2>&1 || return 1
    docker info >/dev/null 2>&1
}

# -----------------------------------------------------------------------------
# docker_capture_running
#
# Echoes one "<id>\t<name>" line per running container. No filtering: capture
# always covers every running container, exactly as production behaves (D-40).
# -----------------------------------------------------------------------------
docker_capture_running() {
    docker ps --format '{{.ID}}\t{{.Names}}'
}

# -----------------------------------------------------------------------------
# docker_write_state RUN_ID RUN_DIR [ID<TAB>NAME lines on stdin]
#
# Writes the capture to the operational and durable locations. Called BEFORE
# anything is stopped, so that a crash between capture and stop still leaves a
# recoverable record.
# -----------------------------------------------------------------------------
docker_write_state() {
    local run_id="$1"
    local run_dir="$2"
    local containers_json tmp

    containers_json=$(jq -R -s -c '
        split("\n")
        | map(select(length > 0))
        | map(split("\t"))
        | map({ id: .[0], name: (.[1] // "") })
    ')

    mkdir -p "$(dirname "$DOCKER_STATE_FILE")"

    tmp="${DOCKER_STATE_FILE}.tmp.$$"
    jq -n \
        --arg run_id "$run_id" \
        --arg run_dir "$run_dir" \
        --arg captured_at "$(_docker_iso8601_now)" \
        --argjson containers "$containers_json" \
        '{
            schema_version: 1,
            run_id: $run_id,
            run_dir: $run_dir,
            captured_at: $captured_at,
            containers: $containers
        }' > "$tmp" || { rm -f "$tmp"; return 1; }
    mv -f "$tmp" "$DOCKER_STATE_FILE"

    # Durable copy for the report and for post-mortem analysis.
    if [ -n "$run_dir" ] && [ -d "$run_dir" ]; then
        cp -f "$DOCKER_STATE_FILE" "${run_dir}/docker-captured.json"
    fi
}

# -----------------------------------------------------------------------------
# docker_state_exists / docker_state_valid
# -----------------------------------------------------------------------------
docker_state_exists() {
    [ -f "$DOCKER_STATE_FILE" ]
}

docker_state_valid() {
    jq -e '.containers | type == "array"' "$DOCKER_STATE_FILE" >/dev/null 2>&1
}

# -----------------------------------------------------------------------------
# docker_state_get JQ_QUERY
# -----------------------------------------------------------------------------
docker_state_get() {
    jq -r "$1" "$DOCKER_STATE_FILE"
}

# -----------------------------------------------------------------------------
# docker_state_ids / docker_state_name_of
# -----------------------------------------------------------------------------
docker_state_ids() {
    docker_state_get '.containers[].id'
}

docker_state_name_of() {
    jq -r --arg id "$1" '.containers[] | select(.id == $id) | .name' "$DOCKER_STATE_FILE"
}

# -----------------------------------------------------------------------------
# docker_clear_state
#
# Removes the operational state file. Only called once recovery is confirmed
# (D-29); the durable copy in the run directory is deliberately left in place.
# -----------------------------------------------------------------------------
docker_clear_state() {
    rm -f "$DOCKER_STATE_FILE"
}

# -----------------------------------------------------------------------------
# docker_container_exists ID
# -----------------------------------------------------------------------------
docker_container_exists() {
    docker inspect -f '{{.State.Running}}' "$1" >/dev/null 2>&1
}

# -----------------------------------------------------------------------------
# docker_container_running ID
#
# Returns 0 only when the container is actually in the running state. Used
# instead of trusting `docker start`'s exit code (D-33).
# -----------------------------------------------------------------------------
docker_container_running() {
    local state
    state=$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null) || return 1
    [ "$state" = "true" ]
}

# -----------------------------------------------------------------------------
# docker_stop_ids ID...
#
# Stops all given containers in a single call so they go down in parallel and
# the downtime window stays as short as possible (D-30). IDs are passed as
# real arguments rather than relying on unquoted word-splitting the way the V2
# script does. The aggregate exit code is intentionally ignored: per-container
# verification by the caller is what decides the outcome.
# -----------------------------------------------------------------------------
docker_stop_ids() {
    [ $# -gt 0 ] || return 0
    docker stop -t "$DOCKER_STOP_TIMEOUT" "$@" 2>&1 || true
}

# -----------------------------------------------------------------------------
# docker_kill_id ID
# -----------------------------------------------------------------------------
docker_kill_id() {
    docker kill "$1" 2>&1 || true
}

# -----------------------------------------------------------------------------
# docker_start_ids ID...
#
# Starts all given containers in a single call. No dependency ordering: a
# container that dies because a dependency was not up yet is handled by the
# retry pass instead (D-32, D-35).
# -----------------------------------------------------------------------------
docker_start_ids() {
    [ $# -gt 0 ] || return 0
    docker start "$@" 2>&1 || true
}

# -----------------------------------------------------------------------------
# docker_backoff_for ATTEMPT
#
# Echoes the backoff seconds for a 1-based attempt number, reusing the last
# configured interval once the list is exhausted.
# -----------------------------------------------------------------------------
docker_backoff_for() {
    local attempt="$1"
    local -a intervals
    read -r -a intervals <<< "$DOCKER_RESTORE_BACKOFF"

    if [ "${#intervals[@]}" -eq 0 ]; then
        printf '5\n'
        return 0
    fi

    local idx=$((attempt - 1))
    if [ "$idx" -ge "${#intervals[@]}" ]; then
        idx=$(( ${#intervals[@]} - 1 ))
    fi
    printf '%s\n' "${intervals[$idx]}"
}

# -----------------------------------------------------------------------------
# docker_issues_json  (accepts "code<TAB>context" lines on stdin)
#
# Converts collected per-container findings into the JSON array shape expected
# by $MODULE_ISSUES_FILE and result.json's issues[] (D-11).
# -----------------------------------------------------------------------------
docker_issues_json() {
    jq -R -s -c '
        split("\n")
        | map(select(length > 0))
        | map(split("\t"))
        | map({ code: .[0], context: (.[1] // "") })
    '
}
