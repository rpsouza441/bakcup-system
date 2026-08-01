#!/bin/bash
# =============================================================================
# docker-start.sh - Finalizer that restores the captured containers (DOCK-04)
# =============================================================================
#
# Deliberately thin. All recovery logic lives in bin/docker-recover so that the
# finalizer path and the systemd ExecStopPost path execute exactly the same
# code (DOCK-05). The module contract variables ($MODULE_REASON_FILE,
# $MODULE_SUMMARY_FILE, $MODULE_ISSUES_FILE) are already exported by the runner
# and are inherited by the exec below, which is how per-container results reach
# result.json.
# =============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

exec "${SCRIPT_DIR}/bin/docker-recover"
