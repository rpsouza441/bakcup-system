#!/usr/bin/env bats
# =============================================================================
# severity.bats - the acknowledged-code mechanism and its boundaries
# =============================================================================
#
# This is the phase's core logic, and the tests that matter most are the ones
# proving acknowledgement cannot hide more than it was asked to.
# =============================================================================

load 'test_helper/common'

setup() {
    backup_test_setup
    source "${REPO_ROOT}/lib/severity.sh"
    RESULT="${TEST_TMP_DIR}/result.json"
}

teardown() {
    backup_test_teardown
}

# write_result <backup> <archive> <cloud> <docker>  then module overrides via jq
write_result() {
    jq -n \
        --arg b "${1:-SUCCESS}" --arg a "${2:-SUCCESS}" \
        --arg c "${3:-SUCCESS}" --arg d "${4:-SUCCESS}" \
        '{schema_version: 1, run_id: "t", modules: {},
          aggregate: {backup_status: $b, archive_status: $a,
                      cloud_status: $c, docker_status: $d}}' > "$RESULT"
}

# set_module <name> <status> <reason> [issue_codes...]
set_module() {
    local name="$1" status="$2" reason="$3"
    shift 3
    local issues="[]"
    local code
    for code in "$@"; do
        issues=$(jq -c --arg c "$code" '. + [{code: $c, context: "ctx"}]' <<< "$issues")
    done

    local tmp="${RESULT}.tmp"
    jq --arg m "$name" --arg s "$status" --arg r "$reason" --argjson i "$issues" \
        '.modules[$m] = {name: $m, status: $s,
                         reason_code: (if $r == "" then null else $r end),
                         issues: $i}' "$RESULT" > "$tmp"
    mv -f "$tmp" "$RESULT"
}

@test "with no acknowledged codes the effective status equals the real one" {
    write_result WARNING SUCCESS SUCCESS SUCCESS
    set_module storage WARNING STORAGE_FSCK_UNCORRECTED STORAGE_FSCK_UNCORRECTED
    REPORT_ACKNOWLEDGED_CODES=""

    [ "$(severity_effective_dimension "$RESULT" backup)" = "WARNING" ]
    [ "$(severity_overall "$RESULT")" = "WARNING" ]
}

@test "an acknowledged code stops escalating the subject" {
    write_result WARNING SUCCESS SUCCESS SUCCESS
    set_module storage WARNING STORAGE_FSCK_UNCORRECTED STORAGE_FSCK_UNCORRECTED
    REPORT_ACKNOWLEDGED_CODES="STORAGE_FSCK_UNCORRECTED"

    [ "$(severity_effective_dimension "$RESULT" backup)" = "SUCCESS" ]
    [ "$(severity_overall "$RESULT")" = "SUCCESS" ]
}

@test "the raw dimension is unchanged by acknowledgement" {
    write_result WARNING SUCCESS SUCCESS SUCCESS
    set_module storage WARNING STORAGE_FSCK_UNCORRECTED STORAGE_FSCK_UNCORRECTED
    REPORT_ACKNOWLEDGED_CODES="STORAGE_FSCK_UNCORRECTED"

    # What the report body shows must still be the truth.
    [ "$(severity_raw_dimension "$RESULT" backup)" = "WARNING" ]
}

@test "a module with one acknowledged and one unacknowledged code is NOT downgraded" {
    # The boundary that matters: acknowledging bad sectors must not silence a
    # failed mount reported by the same module.
    write_result FAILED SUCCESS SUCCESS SUCCESS
    set_module storage FAILED STORAGE_MOUNT_FAILED \
        STORAGE_FSCK_UNCORRECTED STORAGE_MOUNT_FAILED
    REPORT_ACKNOWLEDGED_CODES="STORAGE_FSCK_UNCORRECTED"

    [ "$(severity_effective_dimension "$RESULT" backup)" = "FAILED" ]
    [ "$(severity_overall "$RESULT")" = "FAILED" ]
}

@test "acknowledging the primary code alone is not enough when issues differ" {
    write_result WARNING SUCCESS SUCCESS SUCCESS
    set_module storage WARNING STORAGE_FSCK_UNCORRECTED \
        STORAGE_FSCK_UNCORRECTED STORAGE_VERIFY_FAILED
    REPORT_ACKNOWLEDGED_CODES="STORAGE_FSCK_UNCORRECTED"

    [ "$(severity_effective_dimension "$RESULT" backup)" = "WARNING" ]
}

@test "a failure with no reason code at all is never downgraded" {
    # Otherwise an unexplained failure could be silenced by an unrelated entry
    # in the acknowledged list.
    write_result FAILED SUCCESS SUCCESS SUCCESS
    set_module rsync FAILED ""
    REPORT_ACKNOWLEDGED_CODES="STORAGE_FSCK_UNCORRECTED SMART_DEVICE_ALERT"

    [ "$(severity_effective_dimension "$RESULT" backup)" = "FAILED" ]
}

@test "acknowledgement is per code, not per module" {
    write_result SUCCESS SUCCESS FAILED SUCCESS
    set_module onedrive FAILED ONEDRIVE_UPLOAD_FAILED ONEDRIVE_UPLOAD_FAILED
    REPORT_ACKNOWLEDGED_CODES="STORAGE_FSCK_UNCORRECTED"

    [ "$(severity_effective_dimension "$RESULT" cloud)" = "FAILED" ]
}

@test "the overall status is the worst effective dimension" {
    write_result SUCCESS SUCCESS FAILED WARNING
    set_module onedrive FAILED ONEDRIVE_UPLOAD_FAILED ONEDRIVE_UPLOAD_FAILED
    set_module docker-start WARNING DOCKER_CONTAINER_MISSING DOCKER_CONTAINER_MISSING

    [ "$(severity_overall "$RESULT")" = "FAILED" ]
}

@test "suppressed findings are enumerated with the code that suppressed them" {
    write_result WARNING SUCCESS SUCCESS SUCCESS
    set_module storage WARNING STORAGE_FSCK_UNCORRECTED STORAGE_FSCK_UNCORRECTED
    REPORT_ACKNOWLEDGED_CODES="STORAGE_FSCK_UNCORRECTED"

    findings=$(severity_suppressed_findings "$RESULT")
    [[ "$findings" == *"storage"* ]]
    [[ "$findings" == *"STORAGE_FSCK_UNCORRECTED"* ]]
    severity_was_downgraded "$RESULT"
}

@test "nothing is reported as suppressed when nothing was" {
    write_result SUCCESS SUCCESS SUCCESS SUCCESS
    REPORT_ACKNOWLEDGED_CODES="STORAGE_FSCK_UNCORRECTED"

    [ -z "$(severity_suppressed_findings "$RESULT")" ]
    ! severity_was_downgraded "$RESULT"
}

@test "a clean run produces a short subject with no dimensions named" {
    write_result SUCCESS SUCCESS SUCCESS SUCCESS

    subject=$(severity_subject "$RESULT" "srv1")
    [[ "$subject" == "[OK] Backup srv1 "* ]]
    [[ "$subject" != *":"*":"* ]]
    [[ "$subject" != *"CLOUD"* ]]
}

@test "only the failing dimension is named in the subject" {
    write_result SUCCESS SUCCESS FAILED SUCCESS
    set_module onedrive FAILED ONEDRIVE_UPLOAD_FAILED ONEDRIVE_UPLOAD_FAILED

    subject=$(severity_subject "$RESULT" "srv1")
    [[ "$subject" == "[ERROR]"* ]]
    [[ "$subject" == *"CLOUD:FAILED"* ]]
    [[ "$subject" != *"BACKUP:"* ]]
    [[ "$subject" != *"DOCKER:"* ]]
}

@test "several failing dimensions are all named" {
    write_result FAILED SUCCESS SUCCESS FAILED
    set_module rsync FAILED RSYNC_EXIT_NONZERO RSYNC_EXIT_NONZERO
    set_module docker-start FAILED DOCKER_RESTORE_INCOMPLETE DOCKER_RESTORE_INCOMPLETE

    subject=$(severity_subject "$RESULT" "srv1")
    [[ "$subject" == *"BACKUP:FAILED"* ]]
    [[ "$subject" == *"DOCKER:FAILED"* ]]
}

@test "an acknowledged condition yields an OK subject while the body keeps the warning" {
    # The scenario this mechanism exists for: permanently degraded disks must
    # not produce a failure email every single day.
    write_result WARNING SUCCESS SUCCESS SUCCESS
    set_module smart WARNING SMART_DEVICE_ALERT SMART_DEVICE_ALERT
    set_module storage WARNING STORAGE_FSCK_UNCORRECTED STORAGE_FSCK_UNCORRECTED
    REPORT_ACKNOWLEDGED_CODES="SMART_DEVICE_ALERT STORAGE_FSCK_UNCORRECTED"

    subject=$(severity_subject "$RESULT" "srv1")
    [[ "$subject" == "[OK]"* ]]
    # ...and the truth is still available.
    [ "$(severity_raw_dimension "$RESULT" backup)" = "WARNING" ]
    severity_was_downgraded "$RESULT"
}

@test "a SKIPPED module does not by itself escalate severity" {
    # Skips are a consequence of an upstream failure, which is already reported.
    write_result FAILED SUCCESS SUCCESS SUCCESS
    set_module rsync SKIPPED DEPENDENCY_FAILED DEPENDENCY_FAILED

    [ "$(severity_effective_dimension "$RESULT" backup)" = "SUCCESS" ]
}
