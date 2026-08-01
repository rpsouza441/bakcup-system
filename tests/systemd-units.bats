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

@test "every repository-owned executable path uses current release" {
    run grep -R -E '^(ExecStart|ExecStopPost)=/opt/backup-system/' "${REPO_ROOT}/systemd"
    [ "$status" -eq 0 ]
    while IFS= read -r line; do
        [[ "$line" == *'/opt/backup-system/current/'* ]]
    done <<< "$output"
}

@test "backup service cannot be enabled directly" {
    ! grep -q '^\[Install\]$' "${REPO_ROOT}/systemd/backup.service"
}

@test "backup service does not require an rclone mount" {
    ! grep -q 'rclone-onedrive' "${REPO_ROOT}/systemd/backup.service"
    ! grep -Eq '^(After|Requires|Wants)=.*rclone' "${REPO_ROOT}/systemd/backup.service"
}

@test "V3 installer does not own provider-specific rclone mount units" {
    source "${REPO_ROOT}/lib/deploy.sh"
    [[ " ${DEPLOY_UNITS[*]} " != *"rclone-onedrive"* ]]
}

@test "V3 owns one provider-neutral mount template without activating it" {
    source "${REPO_ROOT}/lib/deploy.sh"
    [[ " ${DEPLOY_UNITS[*]} " == *" rclone-mount@.service "* ]]
    ! grep -Eq 'onedrive:|gdrive:|s3:' "${REPO_ROOT}/systemd/rclone-mount@.service"

    install_v3 generic-mount-unit
    [ -f "$UNIT_DIR/rclone-mount@.service" ]
    ! grep -Eq 'systemctl (enable|start|restart).*rclone-mount@' "$STUB_CALL_LOG"
}

@test "backup and power-cycle schedules do not catch up after boot" {
    grep -q '^Persistent=false$' "${REPO_ROOT}/systemd/backup.timer"
    grep -q '^Persistent=false$' "${REPO_ROOT}/systemd/power-cycle.timer"
}

@test "installer places but does not activate power-cycle timer" {
    install_v3 units-release
    [ -f "$UNIT_DIR/power-cycle.timer" ]
    ! grep -Eq 'systemctl (enable|start|restart).*power-cycle' "$STUB_CALL_LOG"
}
