#!/bin/bash
# Fixture module: sleeps so tests can send signals (SIGTERM/SIGINT) to the
# parent backup-run process while this module is RUNNING, to verify the
# finalizer trap contract (D-07).
#
# Duration is configurable via FAKE_SLOW_SECONDS (default 5) so tests can
# keep the suite fast while still giving enough time to deliver a signal.
duration="${FAKE_SLOW_SECONDS:-5}"
echo "fixture: slow.sh sleeping for ${duration}s"
sleep "$duration"
echo "fixture: slow.sh finished sleeping"
exit 0
