#!/bin/bash
# =============================================================================
# real-docker-check.sh - non-destructive validation against a real Docker daemon
# =============================================================================
#
# Creates its own throwaway containers, exercises the real capture/stop/restore
# path against them, and removes them afterwards. It never stops anything it did
# not create, so it is safe to run on a host with other workloads.
#
# This is the DOCK-03 proof against a real daemon: one container is deliberately
# stopped before the run and must still be stopped at the end.
#
# Usage: sudo bash tests/real-docker-check.sh
# =============================================================================

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PREFIX="bkptest"
IMAGE="${BKPTEST_IMAGE:-alpine:3.20}"

WORKDIR=$(mktemp -d)
export BACKUP_STATE_DIR="${WORKDIR}/state"
export BACKUP_LOG_DIR="${WORKDIR}/log"
export BACKUP_RUNTIME_DIR="${WORKDIR}/run"
export DOCKER_START_SETTLE_SECONDS=3
export DOCKER_RESTORE_ATTEMPTS=2
export DOCKER_RESTORE_BACKOFF="2 2"
mkdir -p "$BACKUP_STATE_DIR" "$BACKUP_LOG_DIR" "$BACKUP_RUNTIME_DIR"

PASS=0
FAIL=0

check() { # check <description> <expected> <actual>
    if [ "$2" = "$3" ]; then
        printf '  PASS  %s\n' "$1"
        PASS=$((PASS + 1))
    else
        printf '  FAIL  %s (expected "%s", got "%s")\n' "$1" "$2" "$3"
        FAIL=$((FAIL + 1))
    fi
}

cleanup() {
    echo
    echo "Cleaning up test containers"
    docker rm -f "${PREFIX}-a" "${PREFIX}-b" "${PREFIX}-stopped" >/dev/null 2>&1
    rm -rf "$WORKDIR"
}
trap cleanup EXIT

is_running() {
    [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = "true" ]
}

echo "=== real-docker-check: non-destructive, ${PREFIX}-* containers only ==="
docker info >/dev/null 2>&1 || { echo "Docker daemon unavailable"; exit 1; }

docker rm -f "${PREFIX}-a" "${PREFIX}-b" "${PREFIX}-stopped" >/dev/null 2>&1
docker pull "$IMAGE" >/dev/null 2>&1 || true

echo "Creating throwaway containers"
docker run -d --name "${PREFIX}-a" "$IMAGE" sleep 3600 >/dev/null
docker run -d --name "${PREFIX}-b" "$IMAGE" sleep 3600 >/dev/null
docker run -d --name "${PREFIX}-stopped" "$IMAGE" sleep 3600 >/dev/null

# The container that must be left alone: stopped before the backup starts.
docker stop "${PREFIX}-stopped" >/dev/null
sleep 1

echo
echo "--- Capturing and stopping (only our containers are inspected) ---"

# Build a capture state by hand restricted to our containers, so this script
# stays non-destructive while still exercising the real stop/restore code.
# SC1091 is suppressed on each source below: the paths are built from
# $REPO_ROOT at runtime and cannot be resolved statically by the linter.
# shellcheck disable=SC1091
source "${REPO_ROOT}/lib/reason-codes.sh"
# shellcheck disable=SC1091
source "${REPO_ROOT}/lib/logging.sh"
# shellcheck disable=SC1091
source "${REPO_ROOT}/lib/state.sh"
# shellcheck disable=SC1091
source "${REPO_ROOT}/lib/docker.sh"

state_init_run "real-docker-check"
log_init_run "real-docker-check"

docker ps --format '{{.ID}}\t{{.Names}}' \
    | grep -E "\s${PREFIX}-" \
    | docker_write_state "real-docker-check" "$BACKUP_RUN_DIR"

captured=$(jq -r '.containers | length' "$DOCKER_STATE_FILE")
check "captured exactly the two running test containers" "2" "$captured"

captured_names=$(jq -r '.containers[].name' "$DOCKER_STATE_FILE" | sort | tr '\n' ' ')
check "pre-stopped container was not captured" "${PREFIX}-a ${PREFIX}-b " "$captured_names"

mapfile -t ids < <(jq -r '.containers[].id' "$DOCKER_STATE_FILE")
docker_stop_ids "${ids[@]}" >/dev/null

is_running "${PREFIX}-a" && a_state=running || a_state=stopped
check "container a is stopped for the snapshot window" "stopped" "$a_state"

echo
echo "--- Restoring via bin/docker-recover ---"
"${REPO_ROOT}/bin/docker-recover" --state "$DOCKER_STATE_FILE"
recover_rc=$?
check "docker-recover exit code" "0" "$recover_rc"

is_running "${PREFIX}-a" && a_state=running || a_state=stopped
is_running "${PREFIX}-b" && b_state=running || b_state=stopped
is_running "${PREFIX}-stopped" && s_state=running || s_state=stopped

check "container a came back up" "running" "$a_state"
check "container b came back up" "running" "$b_state"
check "pre-stopped container is STILL stopped (DOCK-03)" "stopped" "$s_state"

[ -f "$DOCKER_STATE_FILE" ] && state_left=yes || state_left=no
check "capture state cleared after full recovery" "no" "$state_left"

echo
echo "--- Idempotency: recover again with no pending state ---"
"${REPO_ROOT}/bin/docker-recover" --state "$DOCKER_STATE_FILE"
check "second recover is a successful no-op" "0" "$?"

echo
echo "=== $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
