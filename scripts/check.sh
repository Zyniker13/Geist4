#!/usr/bin/env bash
# Run exactly what CI runs: build, then the full test suite with a time limit.
#
#   scripts/check.sh
#
# The test run is wrapped in scripts/run-bounded.py so a hang is a failure
# (exit 124), not a stall. TEST_TIMEOUT (seconds) bounds the test run; the
# default is 600.
set -eu
cd "$(dirname "$0")/.."

swift build
python3 scripts/run-bounded.py "${TEST_TIMEOUT:-600}" swift test

echo "== check.sh: OK =="
