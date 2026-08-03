#!/usr/bin/env bats
# Pure configuration validation and boundary-safe path matching.

load 'test_helper/common'

setup() {
    backup_test_setup
    source "${REPO_ROOT}/lib/storage-config.sh"
}

teardown() {
    backup_test_teardown
}

@test "/storage2 never matches /storage20" {
    STORAGES=("uuid-2:/storage2:storage2:1")

    run storage_mount_for_path "/storage20/backup"

    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "the longest path-boundary match wins" {
    STORAGES=(
        "uuid-a:/storage:parent:0"
        "uuid-b:/storage/nested:nested:1"
    )

    run storage_mount_for_path "/storage/nested/backup"

    [ "$status" -eq 0 ]
    [ "$output" = "/storage/nested" ]
}

@test "root relative traversal and empty UUID entries are invalid" {
    STORAGES=(
        "uuid-root:/:root:1"
        "uuid-relative:relative:path:0"
        "uuid-dot:/storage/../root:dot:0"
        ":/storage/empty:empty:0"
    )

    run storage_config_issues

    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | grep -c STORAGE_ENTRY_INVALID)" -eq 4 ]
}
