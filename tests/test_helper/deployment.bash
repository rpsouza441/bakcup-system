#!/usr/bin/env bash

deployment_test_setup() {
    export INSTALL_ROOT="${TEST_TMP_DIR}/opt/backup-system"
    export CONFIG_ROOT="${TEST_TMP_DIR}/etc/backup-system"
    export UNIT_DIR="${TEST_TMP_DIR}/etc/systemd/system"
    export BACKUP_STATE_DIR="${TEST_TMP_DIR}/var/lib/backup-system"
    export BACKUP_LOG_DIR="${TEST_TMP_DIR}/var/log/backup-system"
    export BACKUP_RUNTIME_DIR="${TEST_TMP_DIR}/run/backup-system"
    export BACKUP_DATA_ROOT="${TEST_TMP_DIR}/backup-data"
    export STUB_CALL_LOG="${TEST_TMP_DIR}/calls.log"
    export DEPLOY_STUB_BIN="${TEST_TMP_DIR}/stub-bin"
    mkdir -p "$DEPLOY_STUB_BIN" "$BACKUP_DATA_ROOT"
    : > "$STUB_CALL_LOG"
    cp "${REPO_ROOT}/tests/fixtures/bin-stub/systemctl" "$DEPLOY_STUB_BIN/systemctl"
    cp "${REPO_ROOT}/tests/fixtures/bin-stub/systemd-analyze" "$DEPLOY_STUB_BIN/systemd-analyze"
    cp "${REPO_ROOT}/tests/fixtures/bin-stub/rtcwake" "$DEPLOY_STUB_BIN/rtcwake"
    cp "${REPO_ROOT}/tests/fixtures/bin-stub/sync" "$DEPLOY_STUB_BIN/sync"
    chmod 0755 "$DEPLOY_STUB_BIN/systemctl" "$DEPLOY_STUB_BIN/systemd-analyze" \
        "$DEPLOY_STUB_BIN/rtcwake" "$DEPLOY_STUB_BIN/sync"
    export PATH="${DEPLOY_STUB_BIN}:${PATH}"
    export RTCWAKE_BIN="${DEPLOY_STUB_BIN}/rtcwake"
    export SYNC_BIN="${DEPLOY_STUB_BIN}/sync"
    export POWER_CYCLE_ALLOW_NON_ROOT=1
    export BACKUP_CONFIG="${TEST_TMP_DIR}/backup.conf"
    printf 'DATA_SOURCE="%s"\nDATA_DEST="%s"\nSTORAGES=()\n' \
        "$BACKUP_DATA_ROOT/source" "$BACKUP_DATA_ROOT/dest" > "$BACKUP_CONFIG"
    unset STUB_SYSTEMCTL_ENABLED_STATE STUB_SYSTEMCTL_ACTIVE_STATE
    unset STUB_SYSTEMCTL_MOUNT_INSTANCE
    unset STUB_RTCWAKE_FAIL STUB_RTCWAKE_MODES STUB_SYNC_FAIL
}

install_v3() {
    "${REPO_ROOT}/install.sh" --release-id "${1:-test-release}"
}
