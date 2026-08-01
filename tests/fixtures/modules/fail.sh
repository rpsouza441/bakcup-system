#!/bin/bash
# Fixture module: always fails (exit 1) and reports a reason code via the
# MODULE_REASON_FILE contract set up by run_single_module.
echo "fixture: fail.sh running (will fail)"
if [ -n "${MODULE_REASON_FILE:-}" ]; then
    echo "FAKE_EXIT_NONZERO" > "$MODULE_REASON_FILE"
fi
if [ -n "${MODULE_SUMMARY_FILE:-}" ]; then
    echo "Fixture module intentionally failed for isolation testing" > "$MODULE_SUMMARY_FILE"
fi
exit 1
