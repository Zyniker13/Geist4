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

# M7: performance benchmark. Quick mode (default) runs a 20 MB archive; set
# PERF_FULL=1 for the full 200 MB benchmark. The quick run only reports
# throughput; it does not gate on an absolute speed (shared runners make
# absolute thresholds flaky).
echo "== M7 benchmark =="
# Compile the benchmark directly against the Tar sources, so it does not
# depend on where SwiftPM places the release module (the layout differs
# between Xcode's swift build and plain SwiftPM on CI).
PERF_DIR="${TMPDIR:-/tmp}"
if [ "${PERF_FULL:-0}" = "1" ]; then
    PERF_TARGET_BYTES=200000000
else
    PERF_TARGET_BYTES=20000000
fi
mkdir -p "$PERF_DIR"
# Top-level statements are only allowed in a file named main.swift (or a
# single-file compile), so stage the benchmark as main.swift alongside the
# Tar sources for a multi-file release compile.
cp scripts/gen-perf-sample.swift "$PERF_DIR/main.swift"
swiftc -O \
    Sources/Tar/*.swift \
    "$PERF_DIR/main.swift" \
    -o "$PERF_DIR/gen-perf-sample"
PERF_TARGET_BYTES="$PERF_TARGET_BYTES" PERF_CLEANUP=1 \
    "$PERF_DIR/gen-perf-sample" "$PERF_DIR"

echo "== check.sh: OK =="
