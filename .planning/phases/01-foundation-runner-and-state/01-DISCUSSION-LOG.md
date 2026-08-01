# Phase 1: Foundation Runner and State - Discussion Log

> **Audit trail only.** Do not use as input to planning, research, or execution agents.
> Decisions are captured in CONTEXT.md; this log preserves the alternatives considered.

**Date:** 2026-07-17
**Phase:** 1-Foundation Runner and State
**Areas discussed:** Module dependency graph, per-module logs, module result contract, development and deployment

---

## Module Dependency Graph

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Preflight blocking | Granular dependencies; global gate; custom model | Granular dependencies |
| Rsync failure | Fail and skip artifacts; accept partial snapshot; classify by exit code | Fail and skip archive/cloud |
| Docker restore failure after valid rsync | Stop artifact flow; continue artifact flow; retry restoration | Continue artifact flow and retry failed containers |
| Email status | Two explicit dimensions; operational-first subject; compact labels; overall plus components | `[BACKUP:...][DOCKER:...]` |

**User's choice:** Backup creation and container recovery are independent outcomes. A valid rsync continues to TAR and rclone even if container recovery has failures.

**Notes:** Docker is stopped only for rsync. Recovery retries use backoff and target only containers that failed. If rsync fails, Docker is restored and downstream artifact modules are skipped because the snapshot is not valid.

---

## Per-Module Logs

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| stdout/stderr storage | Combined chronological log; separate files; one global log | Combined per-module log |
| Detail level | Full module and summarized orchestrator; duplicate full output; summary only | Full module and summarized orchestrator |
| Formatting | Structured system events plus raw tool output; prefix all lines; plain text | Structured events plus raw output |
| Retry logs | Same file with markers; file per attempt; both | Same file with markers |

**User's choice:** Logs are separated by module and preserve complete diagnostic output without duplicating it into the orchestrator log.

**Notes:** System-generated messages carry timestamp, level, and enum code. External command output remains unchanged.

---

## Module Result Contract

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Reason-code format | Module-prefixed text; generic text; numeric catalog | Module-prefixed text |
| Multiple failures | Primary code plus `issues[]`; first error only; result per item | Primary code plus `issues[]` |
| Code governance | Central catalog; free-form codes; catalog per module | Central catalog |
| Persistence timing | Atomic write per transition; write after module; write only at end | Atomic write per transition |

**User's choice:** Statuses and reason codes must be enum-like and easy to identify programmatically.

**Notes:** Keep human summaries separate from machine-readable identifiers. Unknown codes use a module-specific fallback.

---

## Development and Deployment

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| Development relationship to V2 | Production coexistence; off-server replacement | Off-server replacement |
| Validation environment | Command mocks; WSL/Linux; server only | WSL, then server where necessary |
| First server run | Manual without services; manual systemd unit; immediate cutover | Manual without services/timers |
| Rollback layout | Versioned releases; copied old directory; Git rollback | Versioned releases plus `current` symlink |

**User's choice:** Build the update away from the server, validate commands under WSL, and transfer it only when ready for controlled validation.

**Notes:** The production V2 installation remains untouched during development. The server is used for final environment-specific checks, with scheduling disabled until validation passes.

---

## Agent's Discretion

- Exact bounded backoff schedule and retry count.
- Internal JSON helper and schema-version implementation.
- Detailed reason-code catalog layout.
- WSL test harness and fixture structure.

## Deferred Ideas

- Per-container or per-stack stop, backup, and restart sequencing with explicit source/volume mappings; defer to future `STACK-01` work.


---

## Implementation Tooling and Structure (2026-07-21)

| Decision | Alternatives considered | Selected |
|----------|-------------------------|----------|
| JSON tooling | `jq` (external dep); pure Bash heredoc/printf | `jq` as required V3 dependency |
| Test framework | Bats-core; ad-hoc shell scripts | Bats-core |
| Lock mechanism | PID-file (current V2); `flock` on FD | `flock` on FD (kernel-released) |
| Module registry | Inline in entry point; declarative config file; directory convention with metadata | Inline registration in `bin/backup-run` |
| Atomic JSON write | `jq` to temp + `mv` rename; in-place write; append-only log | `jq` to `.tmp.$$` then `mv -f` |

**User's choice:** All five points confirmed as proposed. No additional constraints raised.

**Details:**

- **jq**: Required dependency, validated in preflight. Enables reliable read-modify-write of `result.json`.
- **Bats-core**: Standard Bash test framework with TAP output and setup/teardown. WSL-compatible. Installed as submodule or system package.
- **flock**: `exec 9>/run/backup-system/backup.lock; flock -n 9` — auto-released on process death, no stale PID-file risk.
- **Inline registry**: Pipeline declared in `bin/backup-run` with `register_module` calls specifying `--depends` and `--finalizer` flags. Single source of truth.
- **Atomic write**: `state_write()` pipes through `jq` to a temp file, then `mv -f` for atomic rename on same filesystem.

**Repo structure confirmed:**

```
bin/backup-run
lib/state.sh
lib/logging.sh
lib/runner.sh
lib/common.sh          (existing V2, kept for compat)
modules/               (empty in Phase 1, stubs in tests)
tests/
  test_helper/
  runner.bats
  state.bats
  logging.bats
  integration.bats
```

---

*Discussion complete. Ready for plan creation.*
