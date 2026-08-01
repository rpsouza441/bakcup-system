#!/bin/bash
# Shared, deliberately small deployment primitives for Backup System V3.

set -uo pipefail

INSTALL_ROOT="${INSTALL_ROOT:-/opt/backup-system}"
CONFIG_ROOT="${CONFIG_ROOT:-/etc/backup-system}"
UNIT_DIR="${UNIT_DIR:-/etc/systemd/system}"
BACKUP_STATE_DIR="${BACKUP_STATE_DIR:-/var/lib/backup-system}"
BACKUP_LOG_DIR="${BACKUP_LOG_DIR:-/var/log/backup-system}"
BACKUP_RUNTIME_DIR="${BACKUP_RUNTIME_DIR:-/run/backup-system}"
DEPLOY_DRY_RUN="${DEPLOY_DRY_RUN:-0}"

# shellcheck disable=SC2034  # consumed by install.sh/uninstall.sh after sourcing
DEPLOY_UNITS=(
    backup.service
    backup.timer
    backup-watchdog.service
    backup-watchdog.timer
    backup-report.service
    backup-report.timer
    backup-mail-retry.service
    backup-mail-retry.timer
    rclone-mount@.service
    power-cycle.service
    power-cycle.timer
)

deploy_log() {
    printf '%s\n' "$*"
}

deploy_quote() {
    printf '%q ' "$@"
}

deploy_run() {
    if [ "$DEPLOY_DRY_RUN" = "1" ]; then
        printf '[dry-run] '
        deploy_quote "$@"
        printf '\n'
        return 0
    fi
    "$@"
}

deploy_validate_release_id() {
    local release_id="${1:-}"
    [[ "$release_id" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]] || {
        echo "Invalid release ID: $release_id" >&2
        return 1
    }
}

deploy_release_path() {
    local release_id="$1"
    deploy_validate_release_id "$release_id" || return 1
    printf '%s/releases/%s\n' "${INSTALL_ROOT%/}" "$release_id"
}

deploy_validate_release() {
    local release_dir="$1" required
    [ -d "$release_dir" ] || { echo "Release directory is missing: $release_dir" >&2; return 1; }
    for required in \
        VERSION bin/backup-run bin/backupctl bin/docker-recover bin/power-cycle bin/rclone-mount \
        lib/config.sh modules/cloud-upload.sh systemd/backup.service systemd/backup.timer \
        systemd/rclone-mount@.service systemd/power-cycle.service systemd/power-cycle.timer; do
        [ -f "$release_dir/$required" ] || {
            echo "Incomplete release: missing $required" >&2
            return 1
        }
    done
    [ -x "$release_dir/bin/backup-run" ] || {
        echo "Incomplete release: bin/backup-run is not executable" >&2
        return 1
    }
    [ -x "$release_dir/bin/rclone-mount" ] || {
        echo "Incomplete release: bin/rclone-mount is not executable" >&2
        return 1
    }
}

deploy_validate_source() {
    local source_root="$1" required
    for required in bin/backup-run bin/backupctl bin/docker-recover bin/power-cycle bin/rclone-mount lib/config.sh modules/cloud-upload.sh systemd/backup.service systemd/backup.timer systemd/rclone-mount@.service systemd/power-cycle.service systemd/power-cycle.timer README.md; do
        [ -f "$source_root/$required" ] || {
            echo "Source tree is missing $required" >&2
            return 1
        }
    done
}

deploy_switch_current() {
    local release_dir="$1" current="${INSTALL_ROOT%/}/current" temporary
    deploy_validate_release "$release_dir" || return 1
    if [ "$DEPLOY_DRY_RUN" = "1" ]; then
        deploy_log "[dry-run] switch $current -> $release_dir"
        return 0
    fi
    if [ -e "$current" ] && [ ! -L "$current" ]; then
        echo "Refusing to replace non-symlink path: $current" >&2
        return 1
    fi
    temporary="${current}.new.$$"
    ln -s "$release_dir" "$temporary"
    # -T is essential: without it, mv may follow an existing directory symlink
    # and place the new link inside the old release instead of replacing it.
    mv -Tf "$temporary" "$current"
}

deploy_systemctl() {
    if [ "$DEPLOY_DRY_RUN" = "1" ]; then
        printf '[dry-run] systemctl '
        deploy_quote "$@"
        printf '\n'
        return 0
    fi
    systemctl "$@"
}
