---
last_mapped: 2026-07-14
focus: quality
---

# Conventions

## Current Bash Style

Current scripts use:

- `#!/bin/bash`
- section headers with long comment banners
- uppercase global variables
- local function definitions for script-local behavior
- `source "${SCRIPT_DIR}/lib/common.sh"`
- plain text logs through `log`, `log_warn`, `log_error`, and `log_success`

Common patterns:

- `SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"`
- `set -e` at the top of most scripts
- direct `exit 1` for module failure
- command output appended to `$LOG_FILE`

## Logging Convention

`lib/common.sh` defines:

- `log`
- `log_error`
- `log_warn`
- `log_success`

Logs have timestamps like:

```text
[YYYY-MM-DD HH:MM:SS] message
```

V3 target wants:

- ISO 8601 timestamps with timezone
- per-run log directory
- per-module log files
- small journal summary
- redaction of sensitive URLs/tokens before report inclusion

## Error Handling Convention

Current convention:

- Modules use shell exit status.
- Orchestrator optionally tolerates failure with `run_service "<module>" "true"`.
- Some failures are counted in `BACKUP_ERRORS`; others are logged but not counted.
- Cleanup and Docker start are normal late phases.

V3 convention should be:

- modules do not call `exit` to control whole flow
- runner captures exit code
- runner writes module status and summary
- dependencies decide `SKIPPED`
- finalizers always run
- final process status is aggregate result

## Configuration Convention

Current config is shell-sourced. That is simple but means config can execute arbitrary shell when sourced.

V3 can keep shell config initially for pragmatism, but should:

- split public examples from real `/etc/backup-system/` config
- keep secrets out of repo
- document root-only permissions for credentials
- validate config before running destructive operations
- produce a clear error in preflight rather than hard exit inside `lib/common.sh`

## Naming Convention

Current artifact naming:

- logs: `backup_YYYYMMDD_HHMMSS.log`
- rsync logs: `rsync_YYYYMMDD_HHMMSS.log`
- SMART logs: `smart_YYYYMMDD_HHMMSS.log`
- TARs: `backup_YYYYMMDD_HHMMSS.tar.gz`

V3 target:

- run ID: ISO-like timestamp with timezone
- TAR name: `server-data_YYYY-MM-DDTHH-MM-SS_HOST.tar.gz`
- manifests include name, size, SHA-256, UTC date, origin, and result

## Safety Conventions Needed

Current code lacks consistent safety conventions for:

- quoting dynamic command arguments
- avoiding `rm -rf` on unvalidated paths
- direct process cleanup on signal
- idempotent finalizers
- avoiding false positives from log text
- avoiding credential leakage in logs/reports

These should become explicit conventions before broad v3 implementation.

