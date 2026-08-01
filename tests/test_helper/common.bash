#!/usr/bin/env bash
# =============================================================================
# common.bash - shared bats setup/teardown and fixtures for Phase 1 tests
# =============================================================================
#
# Every *.bats file should `load '../test_helper/common'` (or the appropriate
# relative path) and call `backup_test_setup` in its `setup()` and
# `backup_test_teardown` in its `teardown()`.
#
# This isolates every test run in a fresh temp directory and points
# BACKUP_STATE_DIR / BACKUP_LOG_DIR / BACKUP_RUNTIME_DIR at it, so tests never
# touch /var/lib, /var/log or /run (required for WSL-first validation, D-20).
# =============================================================================

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export REPO_ROOT

FIXTURES_DIR="${REPO_ROOT}/tests/fixtures/modules"
export FIXTURES_DIR

backup_test_setup() {
    TEST_TMP_DIR="$(mktemp -d)"
    export TEST_TMP_DIR

    export BACKUP_STATE_DIR="${TEST_TMP_DIR}/state"
    export BACKUP_LOG_DIR="${TEST_TMP_DIR}/log"
    export BACKUP_RUNTIME_DIR="${TEST_TMP_DIR}/run"

    mkdir -p "$BACKUP_STATE_DIR" "$BACKUP_LOG_DIR" "$BACKUP_RUNTIME_DIR"
}

backup_test_teardown() {
    [ -n "${TEST_TMP_DIR:-}" ] && rm -rf "$TEST_TMP_DIR"
}

# Loads the four libraries in the correct dependency order into the current
# bats test shell (used by unit-level .bats files that source libs directly
# instead of invoking bin/backup-run as a subprocess).
load_backup_libs() {
    source "${REPO_ROOT}/lib/reason-codes.sh"
    source "${REPO_ROOT}/lib/logging.sh"
    source "${REPO_ROOT}/lib/state.sh"
    source "${REPO_ROOT}/lib/runner.sh"
}
