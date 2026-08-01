#!/usr/bin/env bash
# =============================================================================
# docker.bash - test helper for the Docker phase
# =============================================================================
#
# Puts the docker stub at the front of $PATH and gives tests a compact way to
# declare the container fixture they need.
# =============================================================================

DOCKER_STUB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../fixtures/docker-stub" && pwd)"
export DOCKER_STUB_DIR

docker_test_setup() {
    # Copy into the per-test directory and set the executable bit explicitly.
    # Git checkouts made from Windows can carry the fixture as 0644; pointing
    # PATH at that file would silently fall through to the host's real Docker
    # CLI, which is unacceptable even on a disposable validation host.
    export DOCKER_TEST_BIN="${TEST_TMP_DIR}/docker-bin"
    mkdir -p "$DOCKER_TEST_BIN"
    cp "${DOCKER_STUB_DIR}/docker" "$DOCKER_TEST_BIN/docker"
    chmod 0755 "$DOCKER_TEST_BIN/docker"
    export PATH="${DOCKER_TEST_BIN}:${PATH}"
    export DOCKER_STUB_STATE="${TEST_TMP_DIR}/docker-state"
    export DOCKER_STUB_LOG="${TEST_TMP_DIR}/docker-calls.log"
    export DOCKER_STATE_FILE="${BACKUP_RUNTIME_DIR}/docker-running.list"

    # Keep the suite fast: the real defaults would add minutes of sleeping.
    export DOCKER_STOP_TIMEOUT=1
    export DOCKER_START_SETTLE_SECONDS=0
    export DOCKER_RESTORE_ATTEMPTS=2
    export DOCKER_RESTORE_BACKOFF="0 0"

    : > "$DOCKER_STUB_STATE"
    : > "$DOCKER_STUB_LOG"
}

# stub_container <id> <name> <running:0|1> [behavior]
stub_container() {
    printf '%s %s %s %s\n' "$1" "$2" "$3" "${4:-normal}" >> "$DOCKER_STUB_STATE"
}

# stub_is_running <id-or-name> -> exit 0 when the stub reports it running
stub_is_running() {
    local ref="$1"
    awk -v want="$ref" '($1 == want || $2 == want) && $3 == "1" { found = 1 }
        END { exit !found }' "$DOCKER_STUB_STATE"
}

# stub_exists <id-or-name>
stub_exists() {
    local ref="$1"
    awk -v want="$ref" '$1 == want || $2 == want { found = 1 }
        END { exit !found }' "$DOCKER_STUB_STATE"
}

# Number of times `docker <subcommand>` was invoked.
stub_call_count() {
    grep -c "^$1" "$DOCKER_STUB_LOG" || true
}
