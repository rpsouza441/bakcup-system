#!/bin/bash
# Install or roll back Backup System V3 without implicitly activating schedules.

set -euo pipefail

SOURCE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/deploy.sh
source "$SOURCE_ROOT/lib/deploy.sh"

RELEASE_ID=""
ROLLBACK_ID=""
RETIRE_V2=0

usage() {
    cat <<'EOF'
Usage: ./install.sh [--dry-run] [--release-id ID] [--retire-v2]
       ./install.sh [--dry-run] --rollback ID

Installs an immutable release and selects it through /opt/backup-system/current.
No V3 timer is enabled or started automatically.
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) DEPLOY_DRY_RUN=1 ;;
        --release-id) [ "$#" -ge 2 ] || { echo "--release-id requires a value" >&2; exit 2; }; RELEASE_ID="$2"; shift ;;
        --rollback) [ "$#" -ge 2 ] || { echo "--rollback requires a value" >&2; exit 2; }; ROLLBACK_ID="$2"; shift ;;
        --retire-v2) RETIRE_V2=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

if [ -n "$ROLLBACK_ID" ] && [ -n "$RELEASE_ID" ]; then
    echo "--rollback and --release-id cannot be combined" >&2
    exit 2
fi

validate_units() {
    local units_dir="$1" release_dir="$2" unit verify_dir rc
    local units=()
    command -v systemd-analyze >/dev/null 2>&1 || {
        echo "systemd-analyze is required to validate installed units" >&2
        return 1
    }
    verify_dir="$(mktemp -d "${INSTALL_ROOT%/}/.verify-units.XXXXXX")"
    for unit in "${DEPLOY_UNITS[@]}"; do
        [ -f "$units_dir/$unit" ] || continue
        # `current` intentionally still points at the previous release (or is
        # absent on first install). Verify an equivalent unit set whose command
        # paths resolve directly into the candidate release, then install the
        # original current-based units only after validation succeeds.
        sed "s#${INSTALL_ROOT%/}/current/#${release_dir%/}/#g" \
            "$units_dir/$unit" > "$verify_dir/$unit"
        units+=("$verify_dir/$unit")
    done
    if [ "${#units[@]}" -eq 0 ]; then
        rm -rf -- "$verify_dir"
        echo "No deployment units were found to validate" >&2
        return 1
    fi
    if systemd-analyze verify "${units[@]}"; then
        rc=0
    else
        rc=$?
    fi
    rm -rf -- "$verify_dir"
    return "$rc"
}

stage_units() {
    local release_dir="$1" unit
    UNIT_STAGE="$(mktemp -d "${INSTALL_ROOT%/}/.units.XXXXXX")"
    for unit in "${DEPLOY_UNITS[@]}"; do
        [ -f "$release_dir/systemd/$unit" ] || continue
        sed "s#/opt/backup-system/current/#${INSTALL_ROOT%/}/current/#g" \
            "$release_dir/systemd/$unit" > "$UNIT_STAGE/$unit"
        chmod 0644 "$UNIT_STAGE/$unit"
    done
}

install_staged_units() {
    local unit
    for unit in "${DEPLOY_UNITS[@]}"; do
        [ -f "$UNIT_STAGE/$unit" ] || continue
        install -m 0644 "$UNIT_STAGE/$unit" "$UNIT_DIR/$unit"
    done
}

if [ "$DEPLOY_DRY_RUN" != "1" ]; then
    for required_command in systemctl systemd-analyze install sed mktemp ln mv; do
        command -v "$required_command" >/dev/null 2>&1 || {
            echo "Required deployment command is missing: $required_command" >&2
            exit 1
        }
    done
fi

if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet backup.service >/dev/null 2>&1; then
    echo "backup.service is active; wait for it to finish and verify Docker recovery before installing or rolling back." >&2
    exit 1
fi

if [ -n "$ROLLBACK_ID" ]; then
    deploy_validate_release_id "$ROLLBACK_ID"
    target="$(deploy_release_path "$ROLLBACK_ID")"
    deploy_validate_release "$target"
    if [ "$DEPLOY_DRY_RUN" = "1" ]; then
        deploy_log "[dry-run] validate and restore units from $target"
        deploy_switch_current "$target"
        deploy_log "[dry-run] systemctl daemon-reload"
        deploy_log "Selected release: $ROLLBACK_ID"
        exit 0
    fi
    mkdir -p "$UNIT_DIR"
    stage_units "$target"
    trap 'rm -rf -- "$UNIT_STAGE"' EXIT
    validate_units "$UNIT_STAGE" "$target"
    install_staged_units
    deploy_switch_current "$target"
    systemctl daemon-reload
    deploy_log "Selected release: $ROLLBACK_ID"
    exit 0
fi

deploy_validate_source "$SOURCE_ROOT"
if [ -z "$RELEASE_ID" ]; then
    RELEASE_ID="$(git -C "$SOURCE_ROOT" rev-parse --short=12 HEAD 2>/dev/null || date -u +%Y%m%dT%H%M%SZ)"
fi
deploy_validate_release_id "$RELEASE_ID"
release_dir="$(deploy_release_path "$RELEASE_ID")"

if command -v systemctl >/dev/null 2>&1 && systemctl is-enabled --quiet backup.service 2>/dev/null; then
    if [ "$RETIRE_V2" != "1" ]; then
        echo "An enabled legacy backup.service was detected; rerun with --retire-v2 only during an approved cutover." >&2
        exit 1
    fi
fi
if [ "$DEPLOY_DRY_RUN" = "1" ]; then
    deploy_log "[dry-run] create immutable release $release_dir"
    deploy_log "[dry-run] seed missing configuration in $CONFIG_ROOT"
    deploy_log "[dry-run] validate and install units in $UNIT_DIR"
    [ "$RETIRE_V2" = "1" ] && deploy_log "[dry-run] disable legacy backup.service and backup.timer"
    deploy_log "[dry-run] switch ${INSTALL_ROOT%/}/current -> $release_dir"
    deploy_log "No timer would be enabled or started."
    exit 0
fi

[ ! -e "$release_dir" ] || { echo "Release already exists: $release_dir" >&2; exit 1; }
mkdir -p "$release_dir" "$CONFIG_ROOT" "$UNIT_DIR" "$BACKUP_STATE_DIR" "$BACKUP_LOG_DIR" "$BACKUP_RUNTIME_DIR"

for directory in bin lib modules systemd config; do
    [ -d "$SOURCE_ROOT/$directory" ] || continue
    cp -a "$SOURCE_ROOT/$directory" "$release_dir/$directory"
done
[ ! -f "$SOURCE_ROOT/report-generator.sh" ] || install -m 0755 "$SOURCE_ROOT/report-generator.sh" "$release_dir/report-generator.sh"
[ ! -f "$SOURCE_ROOT/backup-orchestrator.sh" ] || install -m 0755 "$SOURCE_ROOT/backup-orchestrator.sh" "$release_dir/backup-orchestrator.sh"
[ ! -d "$SOURCE_ROOT/docs" ] || cp -a "$SOURCE_ROOT/docs" "$release_dir/docs"
install -m 0644 "$SOURCE_ROOT/README.md" "$release_dir/README.md"
find "$release_dir/bin" -type f -exec chmod 0755 {} +
find "$release_dir/lib" "$release_dir/modules" -type f -name '*.sh' -exec chmod 0755 {} +
find "$release_dir/systemd" "$release_dir/config" -type f -exec chmod 0644 {} +

commit="$(git -C "$SOURCE_ROOT" rev-parse HEAD 2>/dev/null || printf 'unknown')"
{
    printf 'release_id=%s\n' "$RELEASE_ID"
    printf 'git_commit=%s\n' "$commit"
    printf 'installed_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > "$release_dir/VERSION"
chmod 0644 "$release_dir/VERSION"

for pair in "backup.conf.example:backup.conf" "report.conf.example:report.conf"; do
    example="${pair%%:*}"
    destination="${pair##*:}"
    if [ ! -e "$CONFIG_ROOT/$destination" ]; then
        install -m 0600 "$SOURCE_ROOT/config/$example" "$CONFIG_ROOT/$destination"
    fi
done

deploy_validate_release "$release_dir"
stage_units "$release_dir"
trap 'rm -rf -- "$UNIT_STAGE"' EXIT
validate_units "$UNIT_STAGE" "$release_dir"

if [ "$RETIRE_V2" = "1" ]; then
    systemctl disable --now backup.timer 2>/dev/null || true
    systemctl disable backup.service 2>/dev/null || true
fi

install_staged_units
deploy_switch_current "$release_dir"
systemctl daemon-reload
deploy_log "Installed release $RELEASE_ID. No timer was enabled or started."
