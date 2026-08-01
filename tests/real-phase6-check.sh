#!/bin/bash
# Safe-by-default Linux/systemd validation for a disposable host.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OFF_TEST=0

case "${1:-}" in
    "") ;;
    --rtcwake-off-test) OFF_TEST=1 ;;
    -h|--help)
        echo "Usage: $0 [--rtcwake-off-test]"
        exit 0
        ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
esac

for command_name in bash bats shellcheck systemd-analyze; do
    command -v "$command_name" >/dev/null 2>&1 || {
        echo "Missing validation dependency: $command_name" >&2
        exit 1
    }
done

cd "$REPO_ROOT"
bash -n bin/* lib/*.sh modules/*.sh install.sh uninstall.sh tests/real-*.sh
shellcheck bin/* lib/*.sh modules/*.sh install.sh uninstall.sh tests/real-*.sh
bats tests/

check_root="$(mktemp -d)"
trap 'rm -rf -- "$check_root"' EXIT
mkdir -p "$check_root/stub-bin"
cp tests/fixtures/bin-stub/systemctl "$check_root/stub-bin/systemctl"
chmod 0755 "$check_root/stub-bin/systemctl"

export INSTALL_ROOT="$check_root/opt/backup-system"
export CONFIG_ROOT="$check_root/etc/backup-system"
export UNIT_DIR="$check_root/etc/systemd/system"
export BACKUP_STATE_DIR="$check_root/var/lib/backup-system"
export BACKUP_LOG_DIR="$check_root/var/log/backup-system"
export BACKUP_RUNTIME_DIR="$check_root/run/backup-system"
export STUB_CALL_LOG="$check_root/systemctl.log"
export PATH="$check_root/stub-bin:$PATH"

./install.sh --dry-run --release-id phase6-dry-run
[ ! -e "$INSTALL_ROOT" ]
./install.sh --release-id phase6-a
./install.sh --release-id phase6-b
./install.sh --rollback phase6-a
[ "$(readlink "$INSTALL_ROOT/current")" = "$INSTALL_ROOT/releases/phase6-a" ]
grep -q '^git_commit=' "$INSTALL_ROOT/current/VERSION"
[ -x "$INSTALL_ROOT/current/bin/backup-run" ]
systemd-analyze verify "$UNIT_DIR"/*.service "$UNIT_DIR"/*.timer
./uninstall.sh
[ ! -e "$INSTALL_ROOT/current" ]
[ -f "$INSTALL_ROOT/releases/phase6-a/VERSION" ]

echo "PHASE6_SAFE_HOST_CHECK_OK"

if [ "$OFF_TEST" = "1" ]; then
    [ "${BACKUP_SYSTEM_CONFIRM_RTCWAKE_OFF:-}" = "POWER_OFF_DISPOSABLE_HOST" ] || {
        echo "Set BACKUP_SYSTEM_CONFIRM_RTCWAKE_OFF=POWER_OFF_DISPOSABLE_HOST to confirm the disposable-host poweroff test." >&2
        exit 1
    }
    [ "$(id -u)" -eq 0 ] || { echo "The real rtcwake off test requires root." >&2; exit 1; }
    unset RTCWAKE_BIN POWER_CYCLE_ALLOW_NON_ROOT BACKUP_CONFIG
    "$REPO_ROOT/bin/power-cycle" check --seconds 300
    "$REPO_ROOT/bin/power-cycle" test --seconds 300
    echo "The disposable host will now request S5 and a five-minute RTC wake."
    "$REPO_ROOT/bin/power-cycle" run --seconds 300
fi
