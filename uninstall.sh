#!/bin/bash
# Remove V3 activation points while preserving releases and operator data.

set -euo pipefail

SOURCE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/deploy.sh
source "$SOURCE_ROOT/lib/deploy.sh"

usage() {
    cat <<'EOF'
Usage: ./uninstall.sh [--dry-run]

Removes only Backup System V3 units and the current symlink. Releases,
configuration, credentials, state, logs, archives and remote objects survive.
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) DEPLOY_DRY_RUN=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

for unit in "${DEPLOY_UNITS[@]}"; do
    if [ -e "$UNIT_DIR/$unit" ]; then
        deploy_systemctl disable --now "$unit" 2>/dev/null || true
        deploy_run rm -f -- "$UNIT_DIR/$unit"
    fi
done

current="${INSTALL_ROOT%/}/current"
if [ -L "$current" ]; then
    deploy_run rm -f -- "$current"
elif [ -e "$current" ]; then
    echo "Refusing to remove non-symlink path: $current" >&2
    exit 1
fi

deploy_systemctl daemon-reload
deploy_log "V3 activation points removed; releases and operator data were preserved."
