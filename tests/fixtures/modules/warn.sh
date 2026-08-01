#!/bin/bash
# Fixture module: reports a WARNING outcome (exit 2 is the runner's WARNING
# convention - see run_single_module in lib/runner.sh).
echo "fixture: warn.sh running (will warn)"
if [ -n "${MODULE_REASON_FILE:-}" ]; then
    echo "FAKE_WARNING_CONDITION" > "$MODULE_REASON_FILE"
fi
if [ -n "${MODULE_SUMMARY_FILE:-}" ]; then
    echo "Fixture module intentionally reported a warning" > "$MODULE_SUMMARY_FILE"
fi
exit 2
