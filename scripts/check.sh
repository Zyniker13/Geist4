#!/usr/bin/env bash
# Run exactly what CI runs: build the reference tool, build the package, then
# the full test suite with a time limit.
#
#   scripts/check.sh
#
# The reference `xz` tool is built from the vendored sources so the
# conformance harness and the fixture cross-checks have their oracle. The test
# run is wrapped in scripts/run-bounded.py so a hang is a failure (exit 124),
# not a stall. TEST_TIMEOUT (seconds) bounds the test run; the default is 600.
set -eu
cd "$(dirname "$0")/.."

# Build the reference xz tool (test tooling only, never part of a product).
scripts/build-reference.sh

swift build
python3 scripts/run-bounded.py "${TEST_TIMEOUT:-600}" swift test

echo "== check.sh: OK =="
