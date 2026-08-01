#!/usr/bin/env bats
# =============================================================================
# watchdog.bats - D-101: a missed run must not be silent
# =============================================================================

load 'test_helper/common'
load 'test_helper/localflow'
load 'test_helper/mail'

setup() {
    backup_test_setup
    localflow_test_setup
    mail_test_setup
    load_backup_libs
    export WATCHDOG_MAX_AGE_HOURS=26
    export WATCHDOG_STALE_RUN_HOURS=8
    export DOCKER_STATE_FILE="${BACKUP_RUNTIME_DIR}/docker-running.list"
}

teardown() {
    backup_test_teardown
}

# seed_run <run_id> <status> <hours_ago>
seed_run() {
    local run_id="$1" status="$2" hours="$3"
    local dir="${BACKUP_STATE_DIR}/runs/${run_id}"
    mkdir -p "$dir"
    local started
    started=$(date -d "${hours} hours ago" +"%Y-%m-%dT%H:%M:%S%:z")
    jq -n --arg id "$run_id" --arg s "$status" --arg started "$started" \
        '{schema_version: 1, run_id: $id, status: $s, started_at: $started,
          finished_at: null, modules: {},
          aggregate: {backup_status: $s}}' > "${dir}/result.json"
    touch -d "${hours} hours ago" "${dir}/result.json"
    ln -sfn "$dir" "${BACKUP_STATE_DIR}/latest"
}

@test "a recent successful run produces no alert" {
    seed_run "recent" SUCCESS 2

    run "${REPO_ROOT}/bin/backup-watchdog"

    [ "$status" -eq 0 ]
    [[ "$output" == *"nada a reportar"* ]]
    [ "$(outbox_count)" -eq 0 ]
}

@test "no run at all raises an alert" {
    run "${REPO_ROOT}/bin/backup-watchdog"

    [ "$status" -eq 1 ]
    [[ "$output" == *"WATCHDOG_NO_RECENT_RUN"* ]]
    [ "$(outbox_count)" -eq 1 ]
}

@test "a run older than the window raises an alert" {
    # This is the Persistent=false consequence: the host booted late, no backup
    # happened, and without this check no message would ever be sent.
    seed_run "stale-day" SUCCESS 40

    run "${REPO_ROOT}/bin/backup-watchdog"

    [ "$status" -eq 1 ]
    [[ "$output" == *"WATCHDOG_NO_RECENT_RUN"* ]]
    [[ "$output" == *"40h"* ]]
}

@test "a run just inside the window does not alert" {
    seed_run "borderline" SUCCESS 25

    run "${REPO_ROOT}/bin/backup-watchdog"

    [ "$status" -eq 0 ]
}

@test "a run stuck at RUNNING raises a staleness alert" {
    seed_run "hung" RUNNING 12

    run "${REPO_ROOT}/bin/backup-watchdog"

    [ "$status" -eq 1 ]
    [[ "$output" == *"WATCHDOG_RUN_STALE"* ]]
}

@test "a RUNNING run inside the stale window is left alone" {
    seed_run "in-progress" RUNNING 1

    run "${REPO_ROOT}/bin/backup-watchdog"

    [ "$status" -eq 0 ]
}

@test "a pending Docker capture with no active run raises an alert" {
    # The highest-value check: this means containers may be stopped right now.
    seed_run "recent" SUCCESS 2
    mkdir -p "$BACKUP_RUNTIME_DIR"
    jq -n '{schema_version: 1, run_id: "old", run_dir: "/tmp/x",
            containers: [{id: "abc", name: "app-one"}]}' > "$DOCKER_STATE_FILE"

    run "${REPO_ROOT}/bin/backup-watchdog"

    [ "$status" -eq 1 ]
    [[ "$output" == *"WATCHDOG_DOCKER_STATE_PENDING"* ]]
    [[ "$output" == *"docker-recover"* ]]
}

@test "a pending capture while a run holds the lock is normal" {
    seed_run "recent" SUCCESS 2
    mkdir -p "$BACKUP_RUNTIME_DIR"
    jq -n '{containers: [{id: "abc", name: "app-one"}]}' > "$DOCKER_STATE_FILE"

    # Hold the run lock, as a backup in flight would.
    (
        exec 9>"${BACKUP_RUNTIME_DIR}/backup.lock"
        flock 9
        sleep 3
    ) &
    holder=$!
    sleep 1

    run "${REPO_ROOT}/bin/backup-watchdog"

    kill "$holder" 2>/dev/null || true
    wait "$holder" 2>/dev/null || true

    [ "$status" -eq 0 ]
    [[ "$output" == *"execucao esta ativa"* ]]
}

@test "the alert email explains why silence would otherwise be misleading" {
    run "${REPO_ROOT}/bin/backup-watchdog"

    msg=$(outbox_latest)
    grep -q 'WATCHDOG DE BACKUP' "$msg"
    grep -q 'silencio seria indistinguivel' "$msg"
    grep -q '^Subject: \[ERROR\] Backup watchdog' "$msg"
}

@test "a watchdog alert spools when SMTP is down, like any other report" {
    export STUB_MSMTP_FAIL=1

    run "${REPO_ROOT}/bin/backup-watchdog"

    [ "$status" -eq 1 ]
    [ "$(spool_count)" -eq 1 ]
    entry=$(spool_latest)
    grep -q 'watchdog' "$entry"
}

@test "several findings are reported together" {
    seed_run "hung" RUNNING 40
    mkdir -p "$BACKUP_RUNTIME_DIR"
    jq -n '{containers: [{id: "abc", name: "app-one"}]}' > "$DOCKER_STATE_FILE"

    run "${REPO_ROOT}/bin/backup-watchdog"

    [ "$status" -eq 1 ]
    [[ "$output" == *"WATCHDOG_NO_RECENT_RUN"* ]]
    [[ "$output" == *"WATCHDOG_RUN_STALE"* ]]
    [[ "$output" == *"WATCHDOG_DOCKER_STATE_PENDING"* ]]
}
