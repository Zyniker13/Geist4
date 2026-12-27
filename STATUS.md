# Status

- **Current milestone:** M0 (skeleton, data, and CI) — done.
- **Last done:** M0 — package `XZ`, `scripts/check.sh` (with `run-bounded.py`), `scripts/build-reference.sh`, CI workflow (actions pinned to SHAs, `contents: read`), the vendored XZ Utils v5.8.5 sources and test files with `SOURCE.md`, `expected.json` (98 reference files), `scripts/make-fixtures.sh` and its 200 committed fixtures with `manifest.json`, and the conformance harness. `scripts/check.sh` passes locally and on CI.
- **Next step:** M1 (the container): stream header and footer, block headers, variable-length integers, the index, padding, concatenated streams, and the integrity checks, with stored LZMA2 chunks only.
- **Blocked on:** nothing.

## Starting pass counts (M0)

- Conformance harness: **0/298 passing** (98 reference test files + 200 fixtures). The decoder is a stub at M0, so every case fails and all 298 are listed in `Tests/Conformance/expected-failures.txt`. The list only ever shrinks.
- Unit tests: 2 passing (the skeleton test and the conformance harness test).

## M0 deliverables

- `Package.swift`: one library product `XZ`, targets `XZ` and `XZTests`.
- `scripts/check.sh`: builds the reference tool, builds the package, runs `swift test` through `run-bounded.py`.
- `scripts/build-reference.sh`: builds the `xz` tool from the vendored sources with the runner's C compiler and the vendored pre-generated build system (no autotools needed).
- `.github/workflows/ci.yml`: `ubuntu-latest` and `macos-latest`, `actions/checkout` pinned to a SHA, `contents: read`.
- `vendor/xz/`: XZ Utils v5.8.5 (tag commit `4ff438ec456af147cd881dc2e168c7d555ef5b51`, checked not 5.6.0/5.6.1), `src/` and `tests/files/`, plus the pre-generated autotools build system; `SOURCE.md` records the release, commit, checksum, and licenses.
- `Tests/Conformance/expected.json`: the 98 reference test files with their kind, the reference tool's outcome, and the README description.
- `scripts/make-fixtures.sh` + `Tests/Conformance/fixtures/`: 200 fixtures (presets 0/1/6/9 with and without extreme, checks none/CRC32/CRC64/SHA-256, several blocks, concatenated streams) over a committed input set, with `manifest.json`. Deterministic (verified by regenerating).
- `Tests/XZTests/ConformanceHarnessTests.swift`: the harness; fails on any failing case the list doesn't name and on any listed case that passes.
- `Tests/Conformance/expected-failures.txt`: all 298 cases, listed because the decoder is a stub.

## Needs the Maintainer

- Nothing yet.

## Log

- 2026-12-27: M0 done: package, check.sh, build-reference.sh, CI, vendored XZ Utils v5.8.5, expected.json, make-fixtures.sh + 200 fixtures, conformance harness (0/298 passing).
- 2026-12-27: repository set up with README, AGENTS, ROADMAP, and STATUS.
