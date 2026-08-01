#!/bin/bash
# =============================================================================
# docker-restore.sh - Restore containers immediately after the snapshot (ARC-01)
# =============================================================================
#
# The same recovery logic as modules/docker-start.sh, registered at a different
# point in the pipeline. This one is an ordinary module that runs right after
# rsync, so the archive and the upload happen with containers already up; that
# is what keeps the downtime window around the snapshot only, instead of
# stretching it across compression and a multi-hour upload as V2 did.
#
# docker-start remains registered as a finalizer and is the guarantee for the
# failure, signal and timeout paths. Having both is safe precisely because
# bin/docker-recover is idempotent: by the time the finalizer runs, the capture
# state has been cleared and it reports DOCKER_NO_PENDING_STATE with success.
# =============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

exec "${SCRIPT_DIR}/bin/docker-recover"
