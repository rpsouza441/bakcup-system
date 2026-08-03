#!/bin/bash
# Validation and path matching for the STORAGES configuration contract.

# shellcheck disable=SC2317
if [ -n "${__BACKUP_STORAGE_CONFIG_LOADED:-}" ]; then
    return 0 2>/dev/null || exit 0
fi
__BACKUP_STORAGE_CONFIG_LOADED=1

storages_count() {
    if [ -n "${STORAGES+x}" ]; then
        printf '%s\n' "${#STORAGES[@]}"
    else
        printf '0\n'
    fi
}

storage_uuid_is_safe() {
    [[ "${1:-}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]]
}

storage_mountpoint_is_safe() {
    local path="${1:-}"

    [[ "$path" == /* ]] || return 1
    [ "$path" != "/" ] || return 1
    [ "${path%/}" = "$path" ] || return 1
    [[ "$path" != *//* ]] || return 1
    [[ "$path" != */./* && "$path" != */. ]] || return 1
    [[ "$path" != */../* && "$path" != */.. ]] || return 1
    [[ "$path" != *$'\t'* && "$path" != *$'\n'* && "$path" != *' '* ]]
}

# Writes CODE<TAB>CONTEXT for every invalid entry. No disk command is called.
storage_config_issues() {
    local entry uuid mount_point label critical extra key
    local -A seen_uuids=()
    local -A seen_mounts=()

    [ "$(storages_count)" -gt 0 ] || return 0

    for entry in "${STORAGES[@]}"; do
        uuid=""
        mount_point=""
        label=""
        critical=""
        extra=""
        IFS=':' read -r uuid mount_point label critical extra <<< "$entry"

        if [ -n "$extra" ] || ! storage_uuid_is_safe "$uuid" || \
            ! storage_mountpoint_is_safe "$mount_point" || \
            [[ "$critical" != "0" && "$critical" != "1" ]]; then
            printf 'STORAGE_ENTRY_INVALID\t%s\n' "$entry"
            continue
        fi

        key="${uuid,,}"
        if [ -n "${seen_uuids[$key]:-}" ]; then
            printf 'STORAGE_UUID_DUPLICATE\t%s\n' "$uuid"
        else
            seen_uuids[$key]=1
        fi

        if [ -n "${seen_mounts[$mount_point]:-}" ]; then
            printf 'STORAGE_MOUNT_DUPLICATE\t%s\n' "$mount_point"
        else
            seen_mounts[$mount_point]=1
        fi
    done
}

storage_config_is_valid() {
    [ -z "$(storage_config_issues)" ]
}

# Returns the longest configured mountpoint containing PATH. Boundary-aware:
# /storage2 contains /storage2/backup, but never /storage20/backup.
storage_mount_for_path() {
    local path="${1:-}" entry uuid mount_point label critical match=""

    [ -n "$path" ] || return 1
    [ "$(storages_count)" -gt 0 ] || return 1

    for entry in "${STORAGES[@]}"; do
        # The full four-field contract is parsed even though matching only
        # needs the mountpoint.
        # shellcheck disable=SC2034
        IFS=':' read -r uuid mount_point label critical <<< "$entry"
        case "$path" in
            "$mount_point"|"$mount_point"/*)
                if [ "${#mount_point}" -gt "${#match}" ]; then
                    match="$mount_point"
                fi
                ;;
        esac
    done

    [ -n "$match" ] || return 1
    printf '%s\n' "$match"
}
