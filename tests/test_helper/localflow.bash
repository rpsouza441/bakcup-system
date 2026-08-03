#!/usr/bin/env bash
# =============================================================================
# localflow.bash - test helper for the Phase 3 modules
# =============================================================================

STUB_BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../fixtures/bin-stub" && pwd)"
export STUB_BIN_DIR

# Puts the command stubs at the front of $PATH and creates the fixture files
# they read. Call after backup_test_setup.
localflow_test_setup() {
    export PATH="${STUB_BIN_DIR}:${PATH}"

    export STUB_CALL_LOG="${TEST_TMP_DIR}/stub-calls.log"
    export STUB_BLKID_MAP="${TEST_TMP_DIR}/blkid-map"
    export STUB_MOUNTED="${TEST_TMP_DIR}/mounted"
    export STUB_FSCK_CODES="${TEST_TMP_DIR}/fsck-codes"
    export STUB_FINDMNT_MAP="${TEST_TMP_DIR}/findmnt-map"
    export STUB_SMART_DEVICES="${TEST_TMP_DIR}/smart-devices"
    export STUB_NTP_COUNTER="${TEST_TMP_DIR}/ntp-counter"

    : > "$STUB_CALL_LOG"
    : > "$STUB_BLKID_MAP"
    : > "$STUB_MOUNTED"
    : > "$STUB_FSCK_CODES"
    : > "$STUB_FINDMNT_MAP"
    : > "$STUB_SMART_DEVICES"

    # Keep the suite fast: real defaults would wait minutes for NTP.
    export NTP_WAIT_SECONDS=2
    export UUID_CHECK_ATTEMPTS=2
    export UUID_CHECK_INTERVAL=0

    # A config file the modules can load, pointing at temp paths.
    export DATA_SOURCE="${TEST_TMP_DIR}/source"
    export DATA_DEST="${TEST_TMP_DIR}/dest"
    mkdir -p "$DATA_SOURCE" "$DATA_DEST"

    export BACKUP_CONFIG="${TEST_TMP_DIR}/backup.conf"
    cat > "$BACKUP_CONFIG" <<EOF
DATA_SOURCE="$DATA_SOURCE"
DATA_DEST="$DATA_DEST"
STORAGES=()
EOF
}

# stub_disk <uuid> <device> <mount_point> [fsck_code]
stub_disk() {
    printf '%s %s\n' "$1" "$2" >> "$STUB_BLKID_MAP"
    if [ -n "${4:-}" ]; then
        printf '%s %s\n' "$2" "$4" >> "$STUB_FSCK_CODES"
    fi
}

# stub_already_mounted <mount_point>
stub_already_mounted() {
    printf '%s\n' "$1" >> "$STUB_MOUNTED"
}

# Marks a resolved device as mounted elsewhere, independently of mountpoint.
stub_device_mounted_at() {
    printf '%s %s\n' "$1" "$2" >> "$STUB_FINDMNT_MAP"
}

# stub_smart_device <device> <type> <health> <realloc> <pending> <offline_unc> <temp>
stub_smart_device() {
    printf '%s %s %s %s %s %s %s\n' "$1" "$2" "$3" "$4" "$5" "$6" "$7" \
        >> "$STUB_SMART_DEVICES"
}

# Writes a config file with the given STORAGES entries (UUID:MOUNT:LABEL:CRITICAL).
stub_config_storages() {
    {
        printf 'DATA_SOURCE="%s"\n' "$DATA_SOURCE"
        printf 'DATA_DEST="%s"\n' "$DATA_DEST"
        printf 'STORAGES=(\n'
        local entry
        for entry in "$@"; do
            printf '    "%s"\n' "$entry"
        done
        printf ')\n'
    } > "$BACKUP_CONFIG"
}

# Makes df report a fixed free amount in GiB, optionally growing per call.
stub_free_space_gb() {
    export STUB_DF_FREE_FILE="${TEST_TMP_DIR}/df-free-kb"
    printf '%s\n' "$(( $1 * 1024 * 1024 ))" > "$STUB_DF_FREE_FILE"
    export STUB_DF_GROW_KB="${2:-0}"
    export STUB_DF_MOUNT="${3:-$DATA_DEST}"
}

# Runs a Phase 3 module through the runner and leaves its result in state.
run_module() {
    local name="$1"
    register_module "$name" --script "${REPO_ROOT}/modules/${name}.sh"
    run_single_module "$name"
}

module_status() {
    state_get ".modules[\"$1\"].status"
}

module_reason() {
    state_get ".modules[\"$1\"].reason_code"
}

module_issue_codes() {
    state_get ".modules[\"$1\"].issues[].code"
}

module_issue_contexts() {
    state_get ".modules[\"$1\"].issues[].context"
}

# -----------------------------------------------------------------------------
# Swaps the stub rsync for the real one while keeping every other stub in place.
#
# Naively stripping the stub directory from $PATH also removes the df stub, and
# the destination mount check then sees /tmp on the root filesystem and refuses
# to run - so the stubs have to be kept and only rsync replaced.
# -----------------------------------------------------------------------------
localflow_use_real_rsync() {
    local dir="${TEST_TMP_DIR}/stubs-no-rsync"
    mkdir -p "$dir"
    # `cat >` rather than `cp`, so a pre-existing symlink in $dir can never be
    # written through to whatever it points at.
    local stub
    for stub in "$STUB_BIN_DIR"/*; do
        cat "$stub" > "${dir}/$(basename "$stub")"
        chmod +x "${dir}/$(basename "$stub")"
    done
    rm -f "${dir}/rsync"

    PATH="$(printf '%s' "$PATH" | tr ':' '\n' | grep -vxF "$STUB_BIN_DIR" | paste -sd:)"
    PATH="${dir}:${PATH}"
    export PATH
}

# -----------------------------------------------------------------------------
# Builds a $PATH containing everything the modules need except one command, so
# the "required command missing" path can be exercised for real.
#
# Overriding $PATH around a run_module call is not an option: that would take jq
# away from the runner itself rather than from the module under test.
# -----------------------------------------------------------------------------
localflow_path_without() {
    local excluded="$1"
    local dir="${TEST_TMP_DIR}/path-without-${excluded}"
    mkdir -p "$dir"

    # Stubs are placed FIRST, and real binaries are symlinked afterwards only
    # for names that have no stub.
    #
    # The order matters for a reason worth remembering: an earlier version
    # symlinked the real binaries first and then copied the stubs over them.
    # `cp` follows a symlink and writes through it, so copying the rsync stub
    # onto a symlink pointing at /usr/bin/rsync overwrote the system binary on
    # the host. A test helper must not be able to damage the machine it runs on.
    local stub name
    for stub in "$STUB_BIN_DIR"/*; do
        name=$(basename "$stub")
        [ "$name" = "$excluded" ] && continue
        cat "$stub" > "${dir}/${name}"
        chmod +x "${dir}/${name}"
    done

    local cmd resolved
    for cmd in bash jq date sed grep awk cut sort head tail tr mktemp rm cat ls \
               dirname basename timeout sleep find paste seq wc chmod mkdir \
               touch cp mv readlink flock rsync hostname tar gzip sha256sum \
               sha1sum stat ln msmtp; do
        [ "$cmd" = "$excluded" ] && continue
        [ -e "${dir}/${cmd}" ] && continue
        resolved=$(PATH="/usr/bin:/bin:/usr/sbin:/sbin" command -v "$cmd" 2>/dev/null) || continue
        ln -sf "$resolved" "${dir}/${cmd}"
    done

    printf '%s\n' "$dir"
}

# Runs a module script directly, outside the runner, when the point of the test
# is the module's own exit code and issue output rather than its recorded state.
run_module_direct() {
    export MODULE_REASON_FILE="${TEST_TMP_DIR}/direct-reason"
    export MODULE_SUMMARY_FILE="${TEST_TMP_DIR}/direct-summary"
    export MODULE_ISSUES_FILE="${TEST_TMP_DIR}/direct-issues"
    : > "$MODULE_REASON_FILE"
    : > "$MODULE_SUMMARY_FILE"
    : > "$MODULE_ISSUES_FILE"

    run bash "${REPO_ROOT}/modules/$1.sh"
}

direct_issue_codes() {
    jq -r '.[].code' "$MODULE_ISSUES_FILE" 2>/dev/null || true
}

direct_issue_contexts() {
    jq -r '.[].context' "$MODULE_ISSUES_FILE" 2>/dev/null || true
}
