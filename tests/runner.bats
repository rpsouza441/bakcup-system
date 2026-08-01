#!/usr/bin/env bats
# =============================================================================
# runner.bats - lib/runner.sh: dependency isolation, skip propagation,
#               mandatory finalizers (D-01, D-02, D-07, TEST-01)
# =============================================================================

load 'test_helper/common'

setup() {
    backup_test_setup
    load_backup_libs
    state_init_run "20260721T140000+0000"
    log_init_run "20260721T140000+0000"
    MODULES_DIR="$FIXTURES_DIR"
}

teardown() {
    backup_test_teardown
}

@test "an independent module's failure does not block a sibling module" {
    register_module a --script "${FIXTURES_DIR}/fail.sh"
    register_module b --script "${FIXTURES_DIR}/succeed.sh"

    run_pipeline_modules

    status_a=$(state_get '.modules["a"].status')
    status_b=$(state_get '.modules["b"].status')

    [ "$status_a" = "FAILED" ]
    [ "$status_b" = "SUCCESS" ]
}

@test "a module depending on a failed module becomes SKIPPED with DEPENDENCY_FAILED" {
    register_module a --script "${FIXTURES_DIR}/fail.sh"
    register_module b --depends a --script "${FIXTURES_DIR}/succeed.sh"

    run_pipeline_modules

    status_b=$(state_get '.modules["b"].status')
    reason_b=$(state_get '.modules["b"].reason_code')

    [ "$status_b" = "SKIPPED" ]
    [ "$reason_b" = "DEPENDENCY_FAILED" ]
}

@test "a module depending on a SUCCESS module runs normally" {
    register_module a --script "${FIXTURES_DIR}/succeed.sh"
    register_module b --depends a --script "${FIXTURES_DIR}/succeed.sh"

    run_pipeline_modules

    status_b=$(state_get '.modules["b"].status')
    [ "$status_b" = "SUCCESS" ]
}

@test "a module depending on a WARNING module is treated as a met dependency" {
    register_module a --script "${FIXTURES_DIR}/warn.sh"
    register_module b --depends a --script "${FIXTURES_DIR}/succeed.sh"

    run_pipeline_modules

    status_a=$(state_get '.modules["a"].status')
    status_b=$(state_get '.modules["b"].status')

    [ "$status_a" = "WARNING" ]
    [ "$status_b" = "SUCCESS" ]
}

@test "transitive skip: a chain of dependents all become SKIPPED" {
    register_module a --script "${FIXTURES_DIR}/fail.sh"
    register_module b --depends a --script "${FIXTURES_DIR}/succeed.sh"
    register_module c --depends b --script "${FIXTURES_DIR}/succeed.sh"

    run_pipeline_modules

    status_b=$(state_get '.modules["b"].status')
    status_c=$(state_get '.modules["c"].status')

    [ "$status_b" = "SKIPPED" ]
    [ "$status_c" = "SKIPPED" ]
}

@test "finalizers run even after a required module FAILED (TEST-01 / D-07)" {
    register_module a --script "${FIXTURES_DIR}/fail.sh"
    register_module z --finalizer --script "${FIXTURES_DIR}/succeed.sh"

    run_pipeline_modules
    run_finalizers

    status_a=$(state_get '.modules["a"].status')
    status_z=$(state_get '.modules["z"].status')

    [ "$status_a" = "FAILED" ]
    [ "$status_z" = "SUCCESS" ]
}

@test "multiple finalizers all run regardless of registration order failures" {
    register_module z1 --finalizer --script "${FIXTURES_DIR}/fail.sh"
    register_module z2 --finalizer --script "${FIXTURES_DIR}/succeed.sh"

    run_finalizers

    status_z1=$(state_get '.modules["z1"].status')
    status_z2=$(state_get '.modules["z2"].status')

    [ "$status_z1" = "FAILED" ]
    [ "$status_z2" = "SUCCESS" ]
}

@test "compute_aggregate_status is FAILED when a required module fails" {
    register_module a --script "${FIXTURES_DIR}/fail.sh"
    run_pipeline_modules

    result=$(compute_aggregate_status)
    [ "$result" = "FAILED" ]
}

@test "compute_aggregate_status is WARNING when an allow-fail module fails" {
    register_module a --script "${FIXTURES_DIR}/fail.sh" --allow-fail
    run_pipeline_modules

    result=$(compute_aggregate_status)
    [ "$result" = "WARNING" ]
}

@test "compute_aggregate_status is SUCCESS when all required modules succeed" {
    register_module a --script "${FIXTURES_DIR}/succeed.sh"
    register_module b --script "${FIXTURES_DIR}/succeed.sh"
    run_pipeline_modules

    result=$(compute_aggregate_status)
    [ "$result" = "SUCCESS" ]
}

@test "run_single_module reports FAILED for a missing module script without crashing the runner" {
    register_module ghost --script "${FIXTURES_DIR}/does-not-exist.sh"
    run_single_module ghost

    status=$(state_get '.modules["ghost"].status')
    reason=$(state_get '.modules["ghost"].reason_code')

    [ "$status" = "FAILED" ]
    [ "$reason" = "MODULE_SCRIPT_NOT_FOUND" ]
}

@test "a module can declare its own status, overriding the exit code" {
    # Guards the case seen for real under `systemctl stop`: Docker recovery
    # completed successfully but `wait` inside the signal handler reported 143,
    # so the run was recorded as FAILED while every container was in fact up.
    script="${TEST_TMP_DIR}/declares.sh"
    cat > "$script" <<'EOS'
#!/bin/bash
echo "work completed successfully"
printf 'SUCCESS\n' > "$MODULE_STATUS_FILE"
exit 143
EOS
    chmod +x "$script"

    register_module declarer --script "$script"
    run_single_module declarer

    status=$(state_get '.modules["declarer"].status')
    exit_code=$(state_get '.modules["declarer"].exit_code')

    [ "$status" = "SUCCESS" ]
    # The real exit code is still recorded, so nothing is hidden.
    [ "$exit_code" = "143" ]
}

@test "an unrecognised declared status is ignored in favour of the exit code" {
    script="${TEST_TMP_DIR}/bad-status.sh"
    cat > "$script" <<'EOS'
#!/bin/bash
printf 'TOTALLY_FINE\n' > "$MODULE_STATUS_FILE"
exit 1
EOS
    chmod +x "$script"

    register_module baddeclarer --script "$script"
    run_single_module baddeclarer

    status=$(state_get '.modules["baddeclarer"].status')
    [ "$status" = "FAILED" ]
}

@test "a module that is killed before declaring falls back to the exit code" {
    script="${TEST_TMP_DIR}/silent.sh"
    cat > "$script" <<'EOS'
#!/bin/bash
exit 9
EOS
    chmod +x "$script"

    register_module silent --script "$script"
    run_single_module silent

    status=$(state_get '.modules["silent"].status')
    [ "$status" = "FAILED" ]
}

@test "a module can report per-item issues through MODULE_ISSUES_FILE" {
    script="${TEST_TMP_DIR}/issuer.sh"
    cat > "$script" <<'EOS'
#!/bin/bash
cat > "$MODULE_ISSUES_FILE" <<'JSON'
[{"code":"DOCKER_START_FAILED","context":"container-a"},
 {"code":"DOCKER_CONTAINER_MISSING","context":"container-b"}]
JSON
exit 2
EOS
    chmod +x "$script"

    register_module issuer --script "$script"
    run_single_module issuer

    count=$(state_get '.modules["issuer"].issues | length')
    first=$(state_get '.modules["issuer"].issues[0].context')
    [ "$count" = "2" ]
    [ "$first" = "container-a" ]
}

@test "malformed MODULE_ISSUES_FILE content is discarded, not written to state" {
    script="${TEST_TMP_DIR}/bad-issues.sh"
    cat > "$script" <<'EOS'
#!/bin/bash
printf 'this is not json\n' > "$MODULE_ISSUES_FILE"
exit 0
EOS
    chmod +x "$script"

    register_module badissuer --script "$script"
    run_single_module badissuer

    count=$(state_get '.modules["badissuer"].issues | length')
    status=$(state_get '.modules["badissuer"].status')
    [ "$count" = "0" ]
    [ "$status" = "SUCCESS" ]
}

@test "modules are aggregated by their declared dimension" {
    register_module local-ok --script "${FIXTURES_DIR}/succeed.sh"
    register_module up-fail --dimension cloud --script "${FIXTURES_DIR}/fail.sh"

    run_pipeline_modules

    # A cloud failure must leave the backup dimension untouched: this is the
    # 11 July defect, where a failed upload was presentable as an overall
    # success because the two were not separated.
    [ "$(compute_dimension_aggregate backup)" = "SUCCESS" ]
    [ "$(compute_dimension_aggregate cloud)" = "FAILED" ]
}

@test "a dimension with no modules aggregates as SUCCESS" {
    register_module only-backup --script "${FIXTURES_DIR}/succeed.sh"
    run_pipeline_modules

    # A pipeline that never reached the cloud has not failed at it.
    [ "$(compute_dimension_aggregate cloud)" = "SUCCESS" ]
}

@test "a registered dimension that is still pending aggregates as FAILED" {
    register_module pending-archive --dimension archive --script "${FIXTURES_DIR}/succeed.sh"

    [ "$(compute_dimension_aggregate archive)" = "FAILED" ]
}

@test "an after-outcome finalizer sees final status and aggregates" {
    reporter="${TEST_TMP_DIR}/reporter.sh"
    cat > "$reporter" <<'EOF'
#!/bin/bash
result="${BACKUP_RUN_DIR}/result.json"
[ "$(jq -r '.status' "$result")" = "SUCCESS" ]
[ "$(jq -r '.aggregate.backup_status' "$result")" = "SUCCESS" ]
[ "$(jq -r '.finished_at != null' "$result")" = "true" ]
EOF
    chmod +x "$reporter"

    register_module primary --script "${FIXTURES_DIR}/succeed.sh"
    register_module reporter --finalizer --after-outcome --dimension none --script "$reporter"

    [ "$(run_pipeline)" = "SUCCESS" ]
    [ "$(state_get '.modules["reporter"].status')" = "SUCCESS" ]
}

@test "an unknown dimension is rejected at registration" {
    run register_module bogus --dimension nonsense --script "${FIXTURES_DIR}/succeed.sh"
    [ "$status" -ne 0 ]
}

@test "a module can report artifacts through MODULE_ARTIFACTS_FILE" {
    script="${TEST_TMP_DIR}/artifacts.sh"
    cat > "$script" <<'EOS'
#!/bin/bash
cat > "$MODULE_ARTIFACTS_FILE" <<'JSON'
[{"kind":"archive","path":"/tmp/backup.tar.gz","size_bytes":"1024"}]
JSON
exit 0
EOS
    chmod +x "$script"

    register_module producer --script "$script"
    run_single_module producer

    count=$(state_get '.modules["producer"].artifacts | length')
    kind=$(state_get '.modules["producer"].artifacts[0].kind')
    [ "$count" = "1" ]
    [ "$kind" = "archive" ]
}

@test "malformed MODULE_ARTIFACTS_FILE content is discarded, not written to state" {
    script="${TEST_TMP_DIR}/bad-artifacts.sh"
    cat > "$script" <<'EOS'
#!/bin/bash
printf 'not json\n' > "$MODULE_ARTIFACTS_FILE"
exit 0
EOS
    chmod +x "$script"

    register_module badproducer --script "$script"
    run_single_module badproducer

    count=$(state_get '.modules["badproducer"].artifacts | length')
    [ "$count" = "0" ]
    [ "$(state_get '.modules["badproducer"].status')" = "SUCCESS" ]
}
