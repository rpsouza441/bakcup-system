#!/bin/bash
# =============================================================================
# severity.sh - Effective severity and acknowledged reason codes (Phase 5)
# =============================================================================
#
# Separates two questions V2 conflated: what escalates the email subject, and
# what appears in the report.
#
# On a server whose destination disks carry permanent SMART alerts and whose
# fsck can report uncorrected errors on every run, an honest status of FAILED
# every single day is useless - the mail stops being read, and the day the
# failure is new nobody notices. So the operator can acknowledge specific reason
# codes, which then stop escalating the subject.
#
# The boundary is strict and deliberate (D-99): acknowledgement affects the
# subject and the severity computation ONLY. The report body always prints the
# real statuses and always lists what was suppressed. Hiding a dying disk from
# the report would invert the purpose of the whole system.
# =============================================================================

# shellcheck disable=SC2317  # `exit 0` only runs if executed, not sourced
if [ -n "${__BACKUP_SEVERITY_LOADED:-}" ]; then
    return 0 2>/dev/null || exit 0
fi
__BACKUP_SEVERITY_LOADED=1

REPORT_ACKNOWLEDGED_CODES="${REPORT_ACKNOWLEDGED_CODES:-}"

# -----------------------------------------------------------------------------
# severity_code_acknowledged CODE
# -----------------------------------------------------------------------------
severity_code_acknowledged() {
    local code="$1"
    [ -n "$code" ] || return 1
    [ -n "$REPORT_ACKNOWLEDGED_CODES" ] || return 1

    local ack
    for ack in $REPORT_ACKNOWLEDGED_CODES; do
        [ "$ack" = "$code" ] && return 0
    done
    return 1
}

# -----------------------------------------------------------------------------
# severity_module_fully_acknowledged RESULT_JSON MODULE
#
# True only when every code the module reported is acknowledged: its primary
# reason_code and each entry in issues[].
#
# The "every" is the important part. Acknowledging "this disk has bad sectors"
# must not also silence "and the mount failed" when both come from the same
# module. A module with a mixture keeps its real status.
# -----------------------------------------------------------------------------
severity_module_fully_acknowledged() {
    local result_file="$1"
    local module="$2"
    local reason code

    reason=$(jq -r --arg m "$module" '.modules[$m].reason_code // ""' "$result_file")

    # Nothing was reported, so there is nothing to acknowledge away. A module
    # that failed without a code must never be downgraded silently.
    if [ -z "$reason" ]; then
        local issue_count
        issue_count=$(jq -r --arg m "$module" '.modules[$m].issues | length' "$result_file")
        [ "$issue_count" = "0" ] && return 1
    else
        severity_code_acknowledged "$reason" || return 1
    fi

    while IFS= read -r code; do
        [ -n "$code" ] || continue
        severity_code_acknowledged "$code" || return 1
    done < <(jq -r --arg m "$module" '.modules[$m].issues[]?.code // empty' "$result_file")

    return 0
}

# -----------------------------------------------------------------------------
# severity_rank STATUS -> 0 SUCCESS, 1 WARNING, 2 FAILED
# -----------------------------------------------------------------------------
severity_rank() {
    case "$1" in
        FAILED) printf '2\n' ;;
        WARNING) printf '1\n' ;;
        *) printf '0\n' ;;
    esac
}

severity_from_rank() {
    case "$1" in
        2) printf 'FAILED\n' ;;
        1) printf 'WARNING\n' ;;
        *) printf 'SUCCESS\n' ;;
    esac
}

# -----------------------------------------------------------------------------
# severity_effective_dimension RESULT_JSON DIMENSION
#
# The dimension's status after acknowledged modules are treated as SUCCESS.
# Dimensions are not stored per module in result.json, so membership is derived
# from the module names the pipeline uses.
# -----------------------------------------------------------------------------
severity_dimension_modules() {
    case "$1" in
        backup) printf 'preflight storage cleanup-pre rsync\n' ;;
        archive) printf 'archive\n' ;;
        # `onedrive` is retained for rendering historical result.json files.
        cloud) printf 'cloud-upload onedrive retention\n' ;;
        docker) printf 'docker-stop docker-restore docker-start\n' ;;
        *) printf '\n' ;;
    esac
}

severity_effective_dimension() {
    local result_file="$1"
    local dimension="$2"
    local worst=0 module status rank

    for module in $(severity_dimension_modules "$dimension"); do
        status=$(jq -r --arg m "$module" '.modules[$m].status // ""' "$result_file")
        [ -n "$status" ] || continue

        case "$status" in
            FAILED|WARNING) ;;
            *) continue ;;
        esac

        if severity_module_fully_acknowledged "$result_file" "$module"; then
            continue
        fi

        rank=$(severity_rank "$status")
        [ "$rank" -gt "$worst" ] && worst="$rank"
    done

    severity_from_rank "$worst"
}

# -----------------------------------------------------------------------------
# severity_raw_dimension RESULT_JSON DIMENSION
#
# The recorded aggregate, untouched by acknowledgement. This is what the report
# body shows.
# -----------------------------------------------------------------------------
severity_raw_dimension() {
    local result_file="$1"
    local dimension="$2"
    jq -r --arg d "${dimension}_status" '.aggregate[$d] // "UNKNOWN"' "$result_file"
}

# -----------------------------------------------------------------------------
# severity_overall RESULT_JSON
#
# Worst effective dimension across all four.
# -----------------------------------------------------------------------------
severity_overall() {
    local result_file="$1"
    local worst=0 dimension rank

    for dimension in backup archive cloud docker; do
        rank=$(severity_rank "$(severity_effective_dimension "$result_file" "$dimension")")
        [ "$rank" -gt "$worst" ] && worst="$rank"
    done

    severity_from_rank "$worst"
}

# -----------------------------------------------------------------------------
# severity_suppressed_findings RESULT_JSON
#
# Echoes "module<TAB>code" for every finding that was acknowledged away, so the
# report can state exactly what stopped escalating the subject and why.
#
# This walks EVERY module in the run, not only those belonging to a dimension.
# An earlier version iterated the four dimensions, which silently excluded
# `smart` - the module carrying exactly the permanent disk alerts an operator is
# most likely to acknowledge. The known-conditions section would then never have
# mentioned them, quietly defeating the transparency D-99 requires.
# -----------------------------------------------------------------------------
severity_suppressed_findings() {
    local result_file="$1"
    local module status code icode

    while IFS= read -r module; do
        [ -n "$module" ] || continue

        status=$(jq -r --arg m "$module" '.modules[$m].status // ""' "$result_file")
        case "$status" in
            FAILED|WARNING) ;;
            *) continue ;;
        esac

        severity_module_fully_acknowledged "$result_file" "$module" || continue

        code=$(jq -r --arg m "$module" '.modules[$m].reason_code // ""' "$result_file")
        [ -n "$code" ] && printf '%s\t%s\n' "$module" "$code"

        while IFS= read -r icode; do
            [ -n "$icode" ] || continue
            [ "$icode" = "$code" ] && continue
            printf '%s\t%s\n' "$module" "$icode"
        done < <(jq -r --arg m "$module" '.modules[$m].issues[]?.code // empty' "$result_file")
    done < <(jq -r '.modules | keys[]' "$result_file" 2>/dev/null)
}

# -----------------------------------------------------------------------------
# severity_was_downgraded RESULT_JSON
# -----------------------------------------------------------------------------
severity_was_downgraded() {
    [ -n "$(severity_suppressed_findings "$1")" ]
}

# -----------------------------------------------------------------------------
# severity_tag STATUS -> the bracketed subject prefix
# -----------------------------------------------------------------------------
severity_tag() {
    case "$1" in
        FAILED) printf '[ERROR]\n' ;;
        WARNING) printf '[WARN]\n' ;;
        *) printf '[OK]\n' ;;
    esac
}

# -----------------------------------------------------------------------------
# severity_subject RESULT_JSON HOST
#
# Overall tag plus only the dimensions that are not effectively SUCCESS (D-97),
# so a clean day stays short and a bad day names the problem in the subject.
# -----------------------------------------------------------------------------
severity_subject() {
    local result_file="$1"
    local host="$2"
    local overall dimension status parts=""

    overall=$(severity_overall "$result_file")

    for dimension in backup archive cloud docker; do
        status=$(severity_effective_dimension "$result_file" "$dimension")
        if [ "$status" != "SUCCESS" ]; then
            parts="${parts} $(printf '%s' "$dimension" | tr '[:lower:]' '[:upper:]'):${status}"
        fi
    done

    if [ -n "$parts" ]; then
        printf '%s Backup %s %s -%s\n' "$(severity_tag "$overall")" "$host" \
            "$(date +%d/%m)" "$parts"
    else
        printf '%s Backup %s %s\n' "$(severity_tag "$overall")" "$host" "$(date +%d/%m)"
    fi
}
