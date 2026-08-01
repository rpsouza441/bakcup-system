#!/bin/bash
# =============================================================================
# real-docker-fullhost.sh - DESTRUCTIVE whole-host validation
# =============================================================================
#
#   *** THIS STOPS EVERY RUNNING CONTAINER ON THIS HOST ***
#
# Capture is deliberately unfiltered (D-40), so this exercises exactly what
# production will do. On a host with unrelated workloads they will be briefly
# interrupted. That is why this script is NOT part of `bats tests/` and has to
# be invoked explicitly with a confirmation flag.
#
# It records the running set before starting and finishes with an unconditional
# recovery attempt, so a bug in the code under test cannot leave the host down
# (D-41a).
#
# Usage: sudo bash tests/real-docker-fullhost.sh --yes-stop-everything
# =============================================================================

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [ "${1:-}" != "--yes-stop-everything" ]; then
    cat >&2 <<'EOF'
Refusing to run without explicit confirmation.

This test stops EVERY running container on this host, including any unrelated
workloads, then restores them. Re-run with:

    sudo bash tests/real-docker-fullhost.sh --yes-stop-everything
EOF
    exit 2
fi

WORKDIR=$(mktemp -d)
export BACKUP_STATE_DIR="${WORKDIR}/state"
export BACKUP_LOG_DIR="${WORKDIR}/log"
export BACKUP_RUNTIME_DIR="${WORKDIR}/run"
export DOCKER_START_SETTLE_SECONDS=5
export DOCKER_RESTORE_ATTEMPTS=3
export DOCKER_RESTORE_BACKOFF="3 5 10"
mkdir -p "$BACKUP_STATE_DIR" "$BACKUP_LOG_DIR" "$BACKUP_RUNTIME_DIR"

BEFORE="${WORKDIR}/before.txt"
AFTER="${WORKDIR}/after.txt"

docker info >/dev/null 2>&1 || { echo "Docker daemon unavailable"; exit 1; }

docker ps --format '{{.Names}}' | sort > "$BEFORE"
BEFORE_COUNT=$(wc -l < "$BEFORE")
echo "=== $BEFORE_COUNT container(s) running before the test ==="
cat "$BEFORE"

# Safety net: whatever happens below, try to bring the host back.
recovery_net() {
    echo
    echo "--- safety net: unconditional recovery attempt ---"
    if [ -f "${BACKUP_RUNTIME_DIR}/docker-running.list" ]; then
        "${REPO_ROOT}/bin/docker-recover" \
            --state "${BACKUP_RUNTIME_DIR}/docker-running.list" || true
    fi

    # Last resort, independent of the code under test: start anything that was
    # running before and is not running now.
    while read -r name; do
        [ -n "$name" ] || continue
        if [ "$(docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null)" != "true" ]; then
            echo "safety net: starting $name"
            docker start "$name" >/dev/null 2>&1 || true
        fi
    done < "$BEFORE"

    sleep 5
    docker ps --format '{{.Names}}' | sort > "$AFTER"

    echo
    echo "=== before/after comparison ==="
    if diff -u "$BEFORE" "$AFTER"; then
        echo "All containers that were running before are running again."
    else
        echo "MISMATCH: the diff above shows containers that did not return."
    fi

    rm -rf "$WORKDIR"
}
trap recovery_net EXIT

echo
echo "=== Running the real pipeline (docker-stop -> snapshot -> docker-start) ==="
"${REPO_ROOT}/bin/backup-run" fullhost-test
RUN_RC=$?
echo "backup-run exit code: $RUN_RC"

RESULT="${BACKUP_STATE_DIR}/runs/fullhost-test/result.json"
if [ -f "$RESULT" ]; then
    echo
    echo "=== result.json summary ==="
    jq -r '
        "run status: \(.status)",
        "backup_status: \(.aggregate.backup_status)   docker_status: \(.aggregate.docker_status)",
        (.modules | to_entries[] | "  \(.key): \(.value.status)  \(.value.reason_code // "")")
    ' "$RESULT"

    echo
    echo "=== per-container issues (if any) ==="
    jq -r '.modules[].issues[]? | "  \(.code)  \(.context)"' "$RESULT"
fi

echo
echo "=== Verifying every previously running container is back ==="
sleep 5
docker ps --format '{{.Names}}' | sort > "$AFTER"
if diff -u "$BEFORE" "$AFTER" >/dev/null; then
    echo "PASS: all $BEFORE_COUNT container(s) restored"
else
    echo "Differences detected (the safety net below will attempt recovery):"
    diff -u "$BEFORE" "$AFTER" || true
fi
