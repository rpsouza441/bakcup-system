---
phase: 06
slug: power-cycle-and-production-rollout
status: passed-safe-host
nyquist_compliant: true
wave_0_complete: true
created: 2026-08-01
---

# Phase 06 - Validation Strategy

## Test Infrastructure

| Property | Value |
|----------|-------|
| **Framework** | Bats 1.10+ plus Bash/ShellCheck/systemd validation |
| **Config file** | existing `tests/test_helper/*.bash` fixtures |
| **Quick run command** | `bats tests/install.bats tests/power-cycle.bats tests/systemd-units.bats` |
| **Full suite command** | `bats tests/ && shellcheck bin/* lib/*.sh modules/*.sh install.sh uninstall.sh tests/real-*.sh` |
| **Estimated runtime** | ~90 seconds locally on Linux; host checks separate |

## Sampling Rate

- After every task: run the affected Bats file and `bash -n` on changed shell scripts.
- After every plan: run the full Bats and ShellCheck suite.
- Before verification: full suite, `systemd-analyze verify`, and disposable-root installer flow must be green.
- Maximum automated feedback latency: 120 seconds.

## Per-Task Verification Map

| Task ID | Plan | Wave | Requirement | Threat Ref | Secure Behavior | Test Type | Automated Command | File Exists | Status |
|---------|------|------|-------------|------------|-----------------|-----------|-------------------|-------------|--------|
| 06-01-01 | 01 | 1 | DEP-01, DEP-02 | T-06-01..03 | dry-run purity, config preservation, safe release ID | integration | `bats tests/install.bats` | Yes | passed |
| 06-01-02 | 01 | 1 | DEP-03 | T-06-07, T-06-08 | validated rollback and non-destructive uninstall | integration | `bats tests/install.bats` | Yes | passed |
| 06-02-01 | 02 | 2 | PWR-01, PWR-02 | T-06-04..06 | no shutdown during backup/pending recovery; safe test modes | integration | `bats tests/power-cycle.bats` | Yes | passed |
| 06-02-02 | 02 | 2 | TEST-05 | T-06-02, T-06-06 | units valid and timers disabled by default | integration | `bats tests/systemd-units.bats` | Yes | passed |
| 06-02-03 | 02 | 2 | DEP-03 | T-06-01..08 | runbooks preserve production boundary | source/manual | documentation keyword review | Yes | passed |

## Wave 0 Requirements

- [x] `tests/test_helper/deployment.bash` - isolated installation roots and host-command call logs.
- [x] `tests/fixtures/bin-stub/rtcwake` - deterministic modes and failure injection.
- [x] `tests/fixtures/bin-stub/sync` - ordering assertion without flushing the host.
- [x] `tests/install.bats`, `tests/power-cycle.bats`, `tests/systemd-units.bats` - Phase 6 coverage.

## Manual-Only Verifications

| Behavior | Requirement | Why Manual | Test Instructions |
|----------|-------------|------------|-------------------|
| Real S5 off/wake | PWR-01 | Hardware/firmware dependent and powers off the host | Disposable VPS or approved host window: `check`, `test --seconds 300`, confirm alarm, then explicit `run` with five-minute wake. |
| Production cutover | DEP-03 | Mutates the real backup server and V2 schedule | Deferred until explicit user conversation; follow `docs/deployment.md`. |
| Seven-cycle sign-off | PWR-02 | Requires seven real daily cycles | Record wake, backup, Docker, local archive, OneDrive, and email evidence daily. |

## Validation Sign-Off

- [x] Every implementation task has automated verification or an explicit Wave 0 dependency.
- [x] No three consecutive tasks lack automated verification.
- [x] Wave 0 covers every missing fixture/test file.
- [x] No watch-mode command is used.
- [x] Expected automated feedback latency is below 120 seconds.
- [x] `nyquist_compliant: true` is set.

**Approval:** implementation and safe disposable-host checks passed. Real S5
off/wake, production cutover, and seven-cycle sign-off remain separate explicit
operator checkpoints.
