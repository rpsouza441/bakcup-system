#!/usr/bin/env bash
# =============================================================================
# mail.bash - test helper for the reporting phase
# =============================================================================

mail_test_setup() {
    export STUB_MSMTP_OUTBOX="${TEST_TMP_DIR}/outbox"
    export SPOOL_DIR="${TEST_TMP_DIR}/spool"
    export REPORT_DIR="${TEST_TMP_DIR}/reports"
    export EMAIL="ops@example.com"
    export EMAIL_FROM="backup@example.com"
    export SPOOL_RETRY_MAX_AGE_HOURS=24
    export REPORT_ACKNOWLEDGED_CODES=""
    mkdir -p "$STUB_MSMTP_OUTBOX" "$SPOOL_DIR" "$REPORT_DIR"
}

outbox_count() {
    find "$STUB_MSMTP_OUTBOX" -type f -name '*.msg' 2>/dev/null | wc -l
}

outbox_latest() {
    find "$STUB_MSMTP_OUTBOX" -type f -name '*.msg' -printf '%T@ %p\n' 2>/dev/null \
        | sort -rn | head -1 | cut -d' ' -f2-
}

spool_count() {
    find "$SPOOL_DIR" -maxdepth 1 -type f -name '*.mail' 2>/dev/null | wc -l
}

spool_latest() {
    find "$SPOOL_DIR" -maxdepth 1 -type f -name '*.mail' -printf '%T@ %p\n' 2>/dev/null \
        | sort -rn | head -1 | cut -d' ' -f2-
}

# Builds a result.json describing a complete run, with overrides applied after.
# make_result <backup> <archive> <cloud> <docker>
make_result() {
    jq -n \
        --arg b "${1:-SUCCESS}" --arg a "${2:-SUCCESS}" \
        --arg c "${3:-SUCCESS}" --arg d "${4:-SUCCESS}" \
        --arg started "2026-07-26T06:30:00+00:00" \
        --arg finished "2026-07-26T07:12:00+00:00" \
        '{schema_version: 1, run_id: "20260726T063000+0000",
          status: "SUCCESS", started_at: $started, finished_at: $finished,
          modules: {},
          aggregate: {backup_status: $b, archive_status: $a,
                      cloud_status: $c, docker_status: $d}}' \
        > "$RESULT"
}

# result_module <name> <status> <reason> [json overrides]
result_module() {
    local name="$1" status="$2" reason="$3" extra="${4:-{\}}"
    local tmp="${RESULT}.tmp"
    jq --arg m "$name" --arg s "$status" --arg r "$reason" --argjson e "$extra" \
        '.modules[$m] = ({name: $m, status: $s,
                          reason_code: (if $r == "" then null else $r end),
                          issues: [], metrics: {}, artifacts: [],
                          duration_seconds: 12} + $e)' "$RESULT" > "$tmp"
    mv -f "$tmp" "$RESULT"
}

# result_issue <module> <code> <context>
result_issue() {
    local tmp="${RESULT}.tmp"
    jq --arg m "$1" --arg c "$2" --arg x "$3" \
        '.modules[$m].issues += [{code: $c, context: $x}]' "$RESULT" > "$tmp"
    mv -f "$tmp" "$RESULT"
}
