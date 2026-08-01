#!/bin/bash
# =============================================================================
# runner.sh - V3 module registration, dependency graph, and execution loop
# =============================================================================
#
# Implements:
#   - register_module / run_pipeline (module registry, D- decisions D-01..D-07)
#   - dependency-based SKIPPED propagation (D-02)
#   - finalizer stage that always runs, including on trap interruption (D-07)
#   - aggregate run status, plus the two-dimension backup/docker split (D-06)
#
# Depends on: lib/state.sh, lib/logging.sh, lib/reason-codes.sh (all must be
# sourced before this file).
# =============================================================================

# shellcheck disable=SC2317  # `exit 0` only runs if executed, not sourced
if [ -n "${__BACKUP_RUNNER_LOADED:-}" ]; then
    return 0 2>/dev/null || exit 0
fi
__BACKUP_RUNNER_LOADED=1

# Directory where module scripts are looked up by default when
# register_module is called without --script (bin/backup-run sets MODULES_DIR
# to tests/fixtures/modules for the Phase 1 self-test pipeline; later phases
# point it at modules/). Intentionally NOT given a value here: the default is
# applied lazily inside register_module so that a caller's own
# MODULES_DIR="${MODULES_DIR:-...}" assignment (before sourcing or before
# calling register_module) is not pre-empted by this file being sourced first.

declare -ga MODULE_ORDER=()
declare -gA MODULE_DEPENDS=()
declare -gA MODULE_FINALIZER=()
declare -gA MODULE_AFTER_OUTCOME=()
declare -gA MODULE_ALLOW_FAIL=()
declare -gA MODULE_SCRIPT=()
declare -gA MODULE_DIMENSION=()

__BACKUP_TRAP_FIRED=0

# PID/name of the module subprocess currently in flight, if any. Tracked so
# the trap handler can best-effort forward the signal to it and record its
# interrupted state (D-13: interrupted runs must retain useful partial
# state) instead of leaving it stuck at RUNNING forever.
CURRENT_MODULE_PID=""
CURRENT_MODULE_NAME=""

# -----------------------------------------------------------------------------
# register_module NAME [--depends "name1 name2 ..."] [--finalizer]
#                       [--after-outcome]
#                       [--allow-fail] [--script PATH] [--dimension NAME]
#
# Registers a module in the pipeline. Registration order is preserved in
# MODULE_ORDER and used as the tie-breaker / finalizer execution order.
#
# --dimension assigns the module to a reported outcome dimension: backup,
# archive, cloud, docker, or "none" to be excluded from every aggregate.
# Defaults to backup. Explicit tagging replaced an earlier heuristic that
# equated "finalizer" with "docker", which stopped holding once the report
# became a finalizer too and Docker restore became an ordinary module.
# -----------------------------------------------------------------------------
register_module() {
    local name="$1"
    shift
    local depends="" finalizer="" after_outcome="" allow_fail="" script="" dimension="backup"

    while [ $# -gt 0 ]; do
        case "$1" in
            --depends)
                depends="$2"
                shift 2
                ;;
            --finalizer)
                finalizer="1"
                shift
                ;;
            --after-outcome)
                after_outcome="1"
                shift
                ;;
            --allow-fail)
                allow_fail="1"
                shift
                ;;
            --script)
                script="$2"
                shift 2
                ;;
            --dimension)
                dimension="$2"
                shift 2
                ;;
            *)
                echo "register_module: unknown option '$1'" >&2
                return 1
                ;;
        esac
    done

    case "$dimension" in
        backup|archive|cloud|docker|none) ;;
        *)
            echo "register_module: unknown dimension '$dimension' for module '$name'" >&2
            return 1
            ;;
    esac

    if [ -n "$after_outcome" ] && [ -z "$finalizer" ]; then
        echo "register_module: --after-outcome requires --finalizer for module '$name'" >&2
        return 1
    fi

    [ -n "$script" ] || script="${MODULES_DIR:-modules}/${name}.sh"

    MODULE_ORDER+=("$name")
    MODULE_DEPENDS["$name"]="$depends"
    MODULE_FINALIZER["$name"]="$finalizer"
    MODULE_AFTER_OUTCOME["$name"]="$after_outcome"
    MODULE_ALLOW_FAIL["$name"]="$allow_fail"
    MODULE_SCRIPT["$name"]="$script"
    MODULE_DIMENSION["$name"]="$dimension"

    module_register "$name"
}

# -----------------------------------------------------------------------------
# Topological sort (Kahn/DFS hybrid via recursive visit) over non-finalizer
# modules only. Finalizers are not part of the dependency graph: they always
# run, in registration order, after the graph is fully processed.
# -----------------------------------------------------------------------------
declare -gA __TOPO_VISITED=()
declare -gA __TOPO_INPROGRESS=()
declare -ga __TOPO_RESULT=()

_topo_visit() {
    local m="$1"

    [ "${__TOPO_VISITED[$m]:-}" = "1" ] && return 0

    if [ "${__TOPO_INPROGRESS[$m]:-}" = "1" ]; then
        echo "runner: dependency cycle detected involving module '$m'" >&2
        return 1
    fi

    if [ -z "${MODULE_SCRIPT[$m]+x}" ]; then
        echo "runner: module '$m' is referenced as a dependency but was never registered" >&2
        return 1
    fi

    __TOPO_INPROGRESS[$m]=1

    local dep
    for dep in ${MODULE_DEPENDS[$m]:-}; do
        _topo_visit "$dep" || return 1
    done

    __TOPO_INPROGRESS[$m]=0
    __TOPO_VISITED[$m]=1
    __TOPO_RESULT+=("$m")
}

topo_sort_modules() {
    __TOPO_VISITED=()
    __TOPO_INPROGRESS=()
    __TOPO_RESULT=()

    local m
    for m in "${MODULE_ORDER[@]}"; do
        [ "${MODULE_FINALIZER[$m]:-}" = "1" ] && continue
        _topo_visit "$m" || return 1
    done

    printf '%s\n' "${__TOPO_RESULT[@]}"
}

# -----------------------------------------------------------------------------
# module_dependencies_ok MODULE
#
# Echoes the name of the first unmet dependency and returns 1 if MODULE has
# a dependency that is not SUCCESS/WARNING. Returns 0 (silent) otherwise.
# -----------------------------------------------------------------------------
module_dependencies_ok() {
    local module="$1"
    local dep dep_status

    for dep in ${MODULE_DEPENDS[$module]:-}; do
        dep_status=$(state_get ".modules[\"${dep}\"].status")
        case "$dep_status" in
            SUCCESS|WARNING) ;;
            *)
                printf '%s\n' "$dep"
                return 1
                ;;
        esac
    done
    return 0
}

# -----------------------------------------------------------------------------
# run_single_module MODULE
#
# Executes MODULE's script as a subprocess, capturing its real exit code
# without letting it terminate the runner (D-01/D-03). Module scripts signal
# outcome via exit code:
#   0 -> SUCCESS   2 -> WARNING   anything else -> FAILED
# and may optionally write to three files whose paths are exported before exec:
#   $MODULE_REASON_FILE   - a single reason code from the central catalog
#   $MODULE_SUMMARY_FILE  - one line of human-readable prose
#   $MODULE_ISSUES_FILE   - a JSON array of {code, context} objects, used when a
#                           module has per-item outcomes to report (e.g. one
#                           entry per container). Invalid JSON is discarded so a
#                           misbehaving module can never corrupt result.json.
#   $MODULE_METRICS_FILE  - a JSON object of the module's own measurements
#                           (rsync statistics, sizes, hashes), kept apart from
#                           status and prose so the report can use real figures.
#   $MODULE_ARTIFACTS_FILE - a JSON array describing files the module produced,
#                           e.g. the archive and its manifest. result.json has
#                           carried an artifacts[] array since Phase 1; this is
#                           what finally populates it.
#   $MODULE_STATUS_FILE   - an explicit status, for modules that know their own
#                           outcome better than their exit code can express.
#                           Needed because a module invoked from inside a signal
#                           handler can finish its work successfully and still
#                           have `wait` report a signal-derived code: observed
#                           with Docker recovery under `systemctl stop`. A
#                           module killed part-way never writes this file, so
#                           the exit code correctly remains the fallback.
# -----------------------------------------------------------------------------
run_single_module() {
    local module="$1"
    local script="${MODULE_SCRIPT[$module]}"
    local log_file
    log_file=$(module_log_path "$module") || return 1

    if [ ! -f "$script" ]; then
        log_orchestrator ERROR MODULE_SCRIPT_NOT_FOUND "Module '$module' script not found: $script"
        module_set_result "$module" "FAILED" "" "MODULE_SCRIPT_NOT_FOUND" \
            "Module script not found: $script"
        return 0
    fi

    module_set_running "$module"
    log_orchestrator INFO MODULE_START "Starting module: $module"
    log_module "$module" INFO MODULE_START "Executing $script"

    local reason_file summary_file issues_file status_file metrics_file artifacts_file
    local exit_code status reason_code summary issues_json declared_status
    local metrics_json artifacts_json
    reason_file=$(mktemp)
    summary_file=$(mktemp)
    issues_file=$(mktemp)
    status_file=$(mktemp)
    metrics_file=$(mktemp)
    artifacts_file=$(mktemp)

    # Run the module in the background and wait for it explicitly. Bash only
    # delivers a trapped signal immediately when blocked in the `wait`
    # builtin on an async job; a foreground command would delay the trap
    # until the module itself exits, which would break the finalizer/Docker
    # recovery guarantee (D-07) for a slow or hung module.
    # The run context has to be handed over explicitly: these are ordinary
    # shell variables in the runner, so without this a module subprocess would
    # not see which run it belongs to and could not write alongside its state.
    MODULE_REASON_FILE="$reason_file" MODULE_SUMMARY_FILE="$summary_file" \
        MODULE_ISSUES_FILE="$issues_file" \
        MODULE_STATUS_FILE="$status_file" \
        MODULE_METRICS_FILE="$metrics_file" \
        MODULE_ARTIFACTS_FILE="$artifacts_file" \
        BACKUP_RUN_ID="${BACKUP_RUN_ID:-}" \
        BACKUP_RUN_DIR="${BACKUP_RUN_DIR:-}" \
        BACKUP_RUN_LOG_DIR="${BACKUP_RUN_LOG_DIR:-}" \
        BACKUP_STATE_DIR="${BACKUP_STATE_DIR:-}" \
        BACKUP_LOG_DIR="${BACKUP_LOG_DIR:-}" \
        BACKUP_RUNTIME_DIR="${BACKUP_RUNTIME_DIR:-}" \
        bash "$script" >> "$log_file" 2>&1 &
    CURRENT_MODULE_PID=$!
    CURRENT_MODULE_NAME="$module"

    # `|| exit_code=$?` rather than a bare `wait`: a failing module makes
    # `wait` return non-zero, which would abort the runner outright under
    # `set -e`. Capturing a module's failure without dying is the whole point
    # of this function (D-01), so it must never depend on errexit being off.
    exit_code=0
    wait "$CURRENT_MODULE_PID" || exit_code=$?
    CURRENT_MODULE_PID=""
    CURRENT_MODULE_NAME=""

    case "$exit_code" in
        0) status="SUCCESS" ;;
        2) status="WARNING" ;;
        *) status="FAILED" ;;
    esac

    # An explicitly declared status wins over the exit code, because a module
    # that reached its own conclusion is a better authority than a wait status
    # that a signal may have rewritten.
    declared_status=""
    if [ -s "$status_file" ]; then
        declared_status=$(tr -d '[:space:]' < "$status_file")
        case "$declared_status" in
            SUCCESS|WARNING|FAILED|SKIPPED) ;;
            *)
                log_module "$module" WARN MODULE_STATUS_INVALID \
                    "Module declared an unrecognised status '$declared_status'; using the exit code instead"
                declared_status=""
                ;;
        esac
    fi

    if [ -n "$declared_status" ] && [ "$declared_status" != "$status" ]; then
        log_module "$module" INFO MODULE_STATUS_DECLARED \
            "Module declared status $declared_status, overriding $status derived from exit $exit_code"
        log_orchestrator INFO MODULE_STATUS_DECLARED \
            "Module '$module' declared status $declared_status (exit code was $exit_code)"
        status="$declared_status"
    fi

    # if-blocks instead of `[ -s f ] && x=$(<f)`: as a standalone statement
    # that list returns non-zero when the file is empty, tripping `set -e`.
    reason_code=""
    if [ -s "$reason_file" ]; then
        reason_code=$(<"$reason_file")
    fi
    summary=""
    if [ -s "$summary_file" ]; then
        summary=$(<"$summary_file")
    fi

    # Per-item results (D-11). Validated as a JSON array before it is allowed
    # anywhere near result.json: a module writing malformed JSON must degrade
    # to an empty list, never break the run's state file.
    issues_json="[]"
    if [ -s "$issues_file" ]; then
        if jq -e 'type == "array"' "$issues_file" >/dev/null 2>&1; then
            issues_json=$(jq -c '.' "$issues_file")
        else
            log_module "$module" WARN MODULE_ISSUES_INVALID \
                "Module wrote an invalid \$MODULE_ISSUES_FILE (not a JSON array); discarding it"
            log_orchestrator WARN MODULE_ISSUES_INVALID \
                "Module '$module' wrote an invalid issues file; discarding it"
        fi
    fi

    metrics_json=""
    if [ -s "$metrics_file" ]; then
        if jq -e 'type == "object"' "$metrics_file" >/dev/null 2>&1; then
            metrics_json=$(jq -c '.' "$metrics_file")
        else
            log_module "$module" WARN MODULE_METRICS_INVALID \
                "Module wrote an invalid \$MODULE_METRICS_FILE (not a JSON object); discarding it"
        fi
    fi

    artifacts_json=""
    if [ -s "$artifacts_file" ]; then
        if jq -e 'type == "array"' "$artifacts_file" >/dev/null 2>&1; then
            artifacts_json=$(jq -c '.' "$artifacts_file")
        else
            log_module "$module" WARN MODULE_ARTIFACTS_INVALID \
                "Module wrote an invalid \$MODULE_ARTIFACTS_FILE (not a JSON array); discarding it"
        fi
    fi

    rm -f "$reason_file" "$summary_file" "$issues_file" "$status_file" \
        "$metrics_file" "$artifacts_file"

    # validate_reason_code returns non-zero when it had to substitute a
    # fallback code; that is the signal to emit the WARN event required by
    # D-10, and it must be consumed explicitly so it cannot trip `set -e`.
    if [ -n "$reason_code" ]; then
        local validated
        if validated=$(validate_reason_code "$module" "$reason_code"); then
            reason_code="$validated"
        else
            log_module "$module" WARN REASON_CODE_UNREGISTERED \
                "Module reported unregistered reason code '$reason_code'; recorded as '$validated'"
            log_orchestrator WARN REASON_CODE_UNREGISTERED \
                "Module '$module' reported unregistered reason code '$reason_code'"
            reason_code="$validated"
        fi
    elif [ "$status" = "FAILED" ]; then
        reason_code=$(validate_reason_code "$module" "") || true
    fi

    if [ -z "$summary" ]; then
        summary="Module '$module' finished with status $status (exit $exit_code)"
    fi

    log_orchestrator INFO MODULE_FINISH "Module '$module' finished: $status"
    log_module "$module" INFO MODULE_FINISH "Finished with status $status (exit $exit_code)"

    module_set_result "$module" "$status" "$exit_code" "$reason_code" "$summary" "$issues_json"

    if [ -n "$metrics_json" ]; then
        module_set_metrics "$module" "$metrics_json"
    fi

    if [ -n "$artifacts_json" ]; then
        module_set_artifacts "$module" "$artifacts_json"
    fi
}

# -----------------------------------------------------------------------------
# run_pipeline_modules
#
# Executes all non-finalizer modules in dependency order. A module whose
# dependency did not reach SUCCESS/WARNING becomes SKIPPED with
# DEPENDENCY_FAILED (D-02) instead of being executed. One module's failure
# never prevents independent modules from running (D-01).
# -----------------------------------------------------------------------------
run_pipeline_modules() {
    local module failed_dep
    local ordered
    ordered=$(topo_sort_modules) || return 1

    while IFS= read -r module; do
        [ -n "$module" ] || continue
        if failed_dep=$(module_dependencies_ok "$module"); then
            run_single_module "$module"
        else
            module_set_skipped "$module" "DEPENDENCY_FAILED" \
                "dependency '$failed_dep' did not reach SUCCESS/WARNING"
            log_orchestrator WARN DEPENDENCY_FAILED \
                "Module '$module' skipped: dependency '$failed_dep' failed"
        fi
    done <<< "$ordered"
}

# -----------------------------------------------------------------------------
# run_finalizers
#
# Runs every module registered with --finalizer, in registration order,
# unconditionally (D-07). Idempotent: a finalizer already in a terminal
# state (from a previous invocation, e.g. via trap) is not re-run.
# -----------------------------------------------------------------------------
run_finalizers() {
    local module current_status

    for module in "${MODULE_ORDER[@]}"; do
        [ "${MODULE_FINALIZER[$module]:-}" = "1" ] || continue

        current_status=$(state_get ".modules[\"${module}\"].status")
        case "$current_status" in
            SUCCESS|WARNING|FAILED|SKIPPED) continue ;;
        esac

        run_single_module "$module"
    done
}

run_finalizers_phase() {
    local phase="$1" module current_status after_outcome

    for module in "${MODULE_ORDER[@]}"; do
        [ "${MODULE_FINALIZER[$module]:-}" = "1" ] || continue
        after_outcome="${MODULE_AFTER_OUTCOME[$module]:-}"
        if [ "$phase" = "before" ]; then
            [ "$after_outcome" != "1" ] || continue
        else
            [ "$after_outcome" = "1" ] || continue
        fi

        current_status=$(state_get ".modules[\"${module}\"].status")
        case "$current_status" in
            SUCCESS|WARNING|FAILED|SKIPPED) continue ;;
        esac
        run_single_module "$module"
    done
}

set_run_outcome() {
    local forced="${1:-}" backup_status archive_status cloud_status docker_status overall
    backup_status=$(compute_dimension_aggregate backup) || backup_status="FAILED"
    archive_status=$(compute_dimension_aggregate archive) || archive_status="FAILED"
    cloud_status=$(compute_dimension_aggregate cloud) || cloud_status="FAILED"
    docker_status=$(compute_dimension_aggregate docker) || docker_status="FAILED"
    run_set_aggregate "$backup_status" "$archive_status" "$cloud_status" "$docker_status"

    if [ -n "$forced" ]; then
        overall="$forced"
    else
        case "${backup_status}:${archive_status}:${cloud_status}:${docker_status}" in
            *FAILED*) overall="FAILED" ;;
            *WARNING*) overall="WARNING" ;;
            *) overall="SUCCESS" ;;
        esac
    fi
    run_finish "$overall"
    printf '%s\n' "$overall"
}

# -----------------------------------------------------------------------------
# Signal handling: guarantee finalizers run on interruption (D-07).
# -----------------------------------------------------------------------------
_runner_trap_handler() {
    local signal="$1"

    [ "$__BACKUP_TRAP_FIRED" = "1" ] && return 0
    __BACKUP_TRAP_FIRED=1

    # Finalizers must not themselves be interruptible. Restoring Docker is the
    # one thing that has to finish, and a repeated signal arriving while a
    # finalizer runs would otherwise cut short the `wait` below.
    trap '' INT TERM HUP

    log_orchestrator WARN FINALIZER_INTERRUPTED \
        "Run interrupted by $signal; running finalizers before exit"

    # Every command here is made errexit-safe with `|| true`. A killed module
    # makes `kill`/`wait` return non-zero, and if that aborted this handler
    # the finalizers below would silently never run - which in production
    # means Docker would be left stopped. This is the single most important
    # guarantee in the system, so it must not depend on shell options.
    if [ -n "$CURRENT_MODULE_NAME" ]; then
        local interrupted_module="$CURRENT_MODULE_NAME"

        # The child may already be gone - systemd's KillMode=control-group
        # signals every process in the unit, so the module often dies before
        # this handler runs. Killing it is therefore conditional, but recording
        # it is not: otherwise the module would be left at RUNNING forever,
        # which is exactly the stale state D-13 forbids.
        if [ -n "$CURRENT_MODULE_PID" ] && kill -0 "$CURRENT_MODULE_PID" 2>/dev/null; then
            kill -TERM "$CURRENT_MODULE_PID" 2>/dev/null || true
            wait "$CURRENT_MODULE_PID" 2>/dev/null || true
        fi

        CURRENT_MODULE_PID=""
        CURRENT_MODULE_NAME=""
        log_orchestrator WARN MODULE_SIGNALED \
            "Module '$interrupted_module' terminated due to $signal" || true
        module_set_result "$interrupted_module" "FAILED" "" "MODULE_SIGNALED" \
            "Module interrupted by $signal before completion" || true
    fi

    run_finalizers_phase before || true

    # Aggregates are set here too, not just on the normal path: a run killed
    # mid-flight still has to leave the report something truthful to read
    # instead of two null fields.
    set_run_outcome FAILED >/dev/null || true
    run_finalizers_phase after || true
    exit 143
}

install_finalizer_trap() {
    trap '_runner_trap_handler EXIT' EXIT
    trap '_runner_trap_handler INT' INT
    trap '_runner_trap_handler TERM' TERM
    trap '_runner_trap_handler HUP' HUP
}

disable_finalizer_trap() {
    __BACKUP_TRAP_FIRED=1
    trap - EXIT INT TERM HUP
}

# -----------------------------------------------------------------------------
# compute_aggregate_status
#
# The backup dimension: whether a usable local snapshot was produced.
# FAILED  if any required (non --allow-fail) backup module is FAILED.
# WARNING if none failed but at least one is WARNING, or an --allow-fail
#         module FAILED.
# SUCCESS otherwise.
# -----------------------------------------------------------------------------
compute_aggregate_status() {
    compute_dimension_aggregate backup
}

# -----------------------------------------------------------------------------
# compute_dimension_aggregate DIMENSION
#
# Same rule applied to the modules tagged with DIMENSION. This replaced
# compute_finalizer_aggregate, which equated "finalizer" with "docker": that
# stopped being true once the report became a finalizer as well and Docker
# restore became an ordinary module running before the archive.
#
# A dimension with no modules at all reports SUCCESS, so a pipeline that does
# not reach the cloud is not described as having failed at it.
# -----------------------------------------------------------------------------
compute_dimension_aggregate() {
    local dimension="$1"
    local module status allow_fail any_failed=0 any_warning=0

    for module in "${MODULE_ORDER[@]}"; do
        [ "${MODULE_DIMENSION[$module]:-backup}" = "$dimension" ] || continue
        status=$(state_get ".modules[\"${module}\"].status")
        allow_fail="${MODULE_ALLOW_FAIL[$module]:-}"
        case "$status" in
            FAILED)
                if [ "$allow_fail" = "1" ]; then
                    any_warning=1
                else
                    any_failed=1
                fi
                ;;
            WARNING) any_warning=1 ;;
            PENDING|RUNNING) any_failed=1 ;;
        esac
    done

    if [ "$any_failed" = "1" ]; then
        printf 'FAILED\n'
    elif [ "$any_warning" = "1" ]; then
        printf 'WARNING\n'
    else
        printf 'SUCCESS\n'
    fi
}

# -----------------------------------------------------------------------------
# run_pipeline
#
# Top-level entry called by bin/backup-run once state/logging are initialized
# and all modules are registered. Echoes the final aggregate run status.
# -----------------------------------------------------------------------------
run_pipeline() {
    install_finalizer_trap

    run_pipeline_modules
    run_finalizers_phase before
    local overall
    overall=$(set_run_outcome)
    run_finalizers_phase after
    disable_finalizer_trap
    printf '%s\n' "$overall"
}
