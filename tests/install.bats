#!/usr/bin/env bats

load 'test_helper/common'
load 'test_helper/deployment'

setup() {
    backup_test_setup
    deployment_test_setup
}

teardown() {
    backup_test_teardown
}

@test "dry-run has no filesystem or mutating systemctl side effects" {
    run "${REPO_ROOT}/install.sh" --dry-run --release-id dry-run-1
    [ "$status" -eq 0 ]
    [ ! -e "$INSTALL_ROOT" ]
    [ ! -e "$CONFIG_ROOT" ]
    [ ! -e "$UNIT_DIR" ]
    ! grep -Eq 'systemctl (enable|disable|start|stop|restart|daemon-reload)' "$STUB_CALL_LOG"
}

@test "install records version, executable commands and current release" {
    run install_v3 release-1
    [ "$status" -eq 0 ]
    [ -f "$INSTALL_ROOT/releases/release-1/VERSION" ]
    grep -q '^git_commit=' "$INSTALL_ROOT/releases/release-1/VERSION"
    [ -x "$INSTALL_ROOT/releases/release-1/bin/backup-run" ]
    [ -x "$INSTALL_ROOT/releases/release-1/bin/rclone-mount" ]
    [ "$(readlink "$INSTALL_ROOT/current")" = "$INSTALL_ROOT/releases/release-1" ]
    grep -q "ExecStart=${INSTALL_ROOT}/current/bin/backup-run" "$UNIT_DIR/backup.service"
    [ -f "$UNIT_DIR/rclone-mount@.service" ]
    ! grep -R -q '/current/current/' "$UNIT_DIR"
}

@test "install preserves existing configuration byte for byte" {
    mkdir -p "$CONFIG_ROOT"
    printf 'operator-secret-config\n' > "$CONFIG_ROOT/backup.conf"
    printf 'operator-report-config\n' > "$CONFIG_ROOT/report.conf"
    before_backup="$(sha256sum "$CONFIG_ROOT/backup.conf" | cut -d' ' -f1)"
    before_report="$(sha256sum "$CONFIG_ROOT/report.conf" | cut -d' ' -f1)"
    install_v3 release-2
    [ "$before_backup" = "$(sha256sum "$CONFIG_ROOT/backup.conf" | cut -d' ' -f1)" ]
    [ "$before_report" = "$(sha256sum "$CONFIG_ROOT/report.conf" | cut -d' ' -f1)" ]
}

@test "install never enables or starts a V3 timer" {
    install_v3 release-3
    ! grep -Eq 'systemctl (enable|start|restart)|--now .*timer' "$STUB_CALL_LOG"
    grep -q 'systemctl daemon-reload' "$STUB_CALL_LOG"
}

@test "enabled legacy service requires explicit retirement" {
    export STUB_SYSTEMCTL_ENABLED_STATE=enabled
    run install_v3 release-4
    [ "$status" -ne 0 ]
    [ ! -e "$INSTALL_ROOT" ]
    run "${REPO_ROOT}/install.sh" --release-id release-4 --retire-v2
    [ "$status" -eq 0 ]
    grep -q 'systemctl disable --now backup.timer' "$STUB_CALL_LOG"
}

@test "an active backup service blocks installation even during cutover" {
    export STUB_SYSTEMCTL_ACTIVE_STATE=active
    run "${REPO_ROOT}/install.sh" --release-id active-backup --retire-v2
    [ "$status" -ne 0 ]
    [[ "$output" == *"backup.service is active"* ]]
    [ ! -e "$INSTALL_ROOT" ]
}

@test "release IDs cannot traverse outside the install root" {
    run "${REPO_ROOT}/install.sh" --release-id ../escape
    [ "$status" -ne 0 ]
    [ ! -e "${TEST_TMP_DIR}/opt/escape" ]
}

@test "rollback rejects incomplete release and leaves current unchanged" {
    install_v3 good-release
    mkdir -p "$INSTALL_ROOT/releases/incomplete"
    run "${REPO_ROOT}/install.sh" --rollback incomplete
    [ "$status" -ne 0 ]
    [ "$(readlink "$INSTALL_ROOT/current")" = "$INSTALL_ROOT/releases/good-release" ]
}

@test "rollback atomically selects a complete prior release" {
    install_v3 release-a
    install_v3 release-b
    run "${REPO_ROOT}/install.sh" --rollback release-a
    [ "$status" -eq 0 ]
    [ "$(readlink "$INSTALL_ROOT/current")" = "$INSTALL_ROOT/releases/release-a" ]
}

@test "uninstall dry-run changes nothing" {
    install_v3 dry-uninstall
    before="$(readlink "$INSTALL_ROOT/current")"
    : > "$STUB_CALL_LOG"
    run "${REPO_ROOT}/uninstall.sh" --dry-run
    [ "$status" -eq 0 ]
    [ "$(readlink "$INSTALL_ROOT/current")" = "$before" ]
    [ -f "$UNIT_DIR/backup.service" ]
    ! grep -Eq 'systemctl (disable|stop|daemon-reload)' "$STUB_CALL_LOG"
}

@test "uninstall removes only activation points and preserves operator data" {
    install_v3 keep-data
    mkdir -p "$BACKUP_STATE_DIR" "$BACKUP_LOG_DIR" "$BACKUP_DATA_ROOT"
    printf config > "$CONFIG_ROOT/sentinel"
    printf state > "$BACKUP_STATE_DIR/sentinel"
    printf log > "$BACKUP_LOG_DIR/sentinel"
    printf backup > "$BACKUP_DATA_ROOT/sentinel"
    printf release > "$INSTALL_ROOT/releases/keep-data/sentinel"
    run "${REPO_ROOT}/uninstall.sh"
    [ "$status" -eq 0 ]
    [ ! -e "$INSTALL_ROOT/current" ]
    [ ! -e "$UNIT_DIR/backup.service" ]
    [ -f "$CONFIG_ROOT/sentinel" ]
    [ -f "$BACKUP_STATE_DIR/sentinel" ]
    [ -f "$BACKUP_LOG_DIR/sentinel" ]
    [ -f "$BACKUP_DATA_ROOT/sentinel" ]
    [ -f "$INSTALL_ROOT/releases/keep-data/sentinel" ]
}

@test "uninstall stops configured generic mount instances before removing template" {
    install_v3 mounted-data
    export STUB_SYSTEMCTL_MOUNT_INSTANCE='rclone-mount@media.service'
    : > "$STUB_CALL_LOG"

    run "${REPO_ROOT}/uninstall.sh"

    [ "$status" -eq 0 ]
    grep -q 'systemctl disable --now rclone-mount@media.service' "$STUB_CALL_LOG"
    [ ! -e "$UNIT_DIR/rclone-mount@.service" ]
}
