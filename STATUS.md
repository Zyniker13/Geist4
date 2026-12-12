# Status

- **Current milestone:** M9 (close the gaps, 0.1.1). M0 to M8 are done and `v0.1.0` is tagged, but a review found the malformed-archive list, the 1 GB memory test, and the 100,000 fuzz run don't meet their gates; see ROADMAP M9.
- **Last done:** M8 — README API guide, `ReadmeExamplesTests.swift` (7 tests), `CHANGELOG.md`, tag `v0.1.0` on `7221932` (CI green on both platforms).
- **Next step:** M9 step 1: the hand-written malformed archives in `bad-archives.json`.
- **Blocked on:** nothing.

## M8 progress

- `README.md`: full API guide — installation, reading (one-shot and streaming), writing (one-shot and streaming), safe extraction with the refusal taxonomy, `.tar.gz` via the system Compression framework, and a performance pointer to `docs/PERF.md`.
- `Tests/TarTests/ReadmeExamplesTests.swift` (7 tests): every README example runs against the real API. The `.tar.gz` example is a real DEFLATE round-trip (`compression_encode_buffer`/`compression_decode_buffer` with `COMPRESSION_ZLIB`), guarded by `#if canImport(Compression)` so it runs on macOS and is skipped on Linux.
- `CHANGELOG.md`: Keep-a-Changelog format; the 0.1.0 entry lists the reader, streaming reader, writer, streaming writer, safe extractor, sparse files, conformance, and docs.

## M7 progress

- `scripts/gen-perf-sample.swift`: 200 MB mixed archive (24,276 entries), benchmarks write one-shot, write streaming, read one-shot, read streaming (memory), and read streaming from disk (`DiskSource`, real I/O). Size via `PERF_TARGET_BYTES`; scratch via `PERF_SCRATCH`.
- `scripts/perf-tarfile.py`: Python `tarfile` comparison on the same archive.
- `docs/PERF.md`: release numbers. Swift read ~3,500–3,950 MB/s vs Python ~570–747 (~5–6x); write ~2,600–2,950 vs ~274–299 (~9x).
- `scripts/check.sh`: quick mode (20 MB) by default; `PERF_FULL=1` for the full 200 MB.

## M6 progress

- `Sources/Tar/TarExtractor.swift` (333): two-phase validate-then-write; refuses `..` escapes, absolute paths, absolute/outside link targets, and specials (unless allowed); masks modes, preserves mtimes, never sets ownership; dirs/symlinks fixed `0o755`; dir mtime deferred until after children.
- `scripts/gen-unsafe-fixtures.py` + `Tests/Fixtures/unsafe-archives.json`: 10 unsafe cases + the fixture-tree oracle, each cross-checked against a real `extractall(filter="data")` (umask 0o022).
- `Tests/TarTests/TarExtractorTests.swift` (4 tests): unsafe refusals, fixture-tree oracle (62 entries), specials refusal, allowSpecials.
- `docs/decisions/0006-safe-extraction.md`: the design and mode/mtime rules.

## Needs the Maintainer

- Nothing yet. The move to BITS-Freeware waits for M9.

## Log

- 2026-12-12: review of 0.1.0: bad-archives list, 1 GB memory test, and 100,000 fuzz run fall short of their gates; M9 added.
- 2026-12-12: M8 done: tagged `v0.1.0` on `7221932` (CI green both platforms); swift-tar complete.
- 2026-12-12: M8: README API guide + 7 example tests (incl. tested .tar.gz round-trip) + CHANGELOG.
- 2026-12-12: M7 performance: benchmark script, Python comparison, docs/PERF.md, quick mode in check.sh.
- 2026-12-12: M6 complete: fixture-tree oracle (62 entries), Linux stat fix, 74 tests.
- Older milestones (M0–M5): see `docs/LOG.md`.
