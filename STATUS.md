# Status

- **Current milestone:** M8 (documentation and 0.1.0) — README, CHANGELOG, and example tests done; tagging next.
- **Last done:** M8 — README API guide (read, stream read, write, stream write, safe extraction, `.tar.gz`), `Tests/TarTests/ReadmeExamplesTests.swift` (7 tests, all README examples verified against the real API, including a tested `.tar.gz` round-trip via the Compression framework on macOS), `CHANGELOG.md`.
- **Next step:** tag `v0.1.0` on a green-CI commit, then list "Move to BITS-Freeware" under Needs the Maintainer.
- **Blocked on:** nothing.

## M8 progress

- `README.md`: full API guide — installation, reading (one-shot and streaming), writing (one-shot and streaming), safe extraction with the refusal taxonomy, `.tar.gz` via the system Compression framework, and a performance pointer to `docs/PERF.md`.
- `Tests/TarTests/ReadmeExamplesTests.swift` (7 tests): every README example runs against the real API. The `.tar.gz` example is a real DEFLATE round-trip (`compression_encode_buffer`/`compression_decode_buffer` with `COMPRESSION_ZLIB`), guarded by `#if canImport(Compression)` so it runs on macOS and is skipped on Linux (the library has no compression by design; the README points Linux users at a DEFLATE library).
- `CHANGELOG.md`: Keep-a-Changelog format; the 0.1.0 entry lists the reader, streaming reader, writer, streaming writer, safe extractor, sparse files, conformance, and docs.

## M7 progress

- `scripts/gen-perf-sample.swift`: builds a 200 MB mixed archive (24,276 entries, file sizes 0/1/511/512/513/4096/65536, dirs and symlinks interleaved), benchmarks write one-shot, write streaming, read one-shot, read streaming (memory), and read streaming from disk (`DiskSource`, real I/O). Size configurable via `PERF_TARGET_BYTES`; scratch dir via `PERF_SCRATCH` (default the external drive).
- `scripts/perf-tarfile.py`: reads/writes the same archive with Python `tarfile` for the comparison.
- `docs/PERF.md`: release-mode numbers. Swift read ~3,500–3,950 MB/s vs Python ~570–747 MB/s (~5–6x); write ~2,600–2,950 vs ~274–299 MB/s (~9x). Reading is well over `tarfile` speed, the M7 requirement.
- `scripts/check.sh`: quick mode (20 MB archive) runs by default; `PERF_FULL=1` runs the full 200 MB. The quick run reports throughput and does not gate on absolute speed (shared runners make thresholds flaky).

## M6 progress

- `Sources/Tar/TarExtractor.swift` (289): `TarExtractionError` enum (outsideDestination, absolutePath, absoluteLink, linkOutside, specialFile), `TarExtractOptions` (modeMask default 0o755, allowSpecials), `TarExtractor.extract(_:to:)`. Phase 1 validates every entry (strip leading `/`, fold `..`, containment, link-target rules, mode mask with tarfile's data-filter adjustment); phase 2 writes. Directories are created first but their mode and mtime are set after all children (creating a child resets the dir mtime — tarfile defers dir attrs for the same reason). Symlink targets are stored literally (symlink(2), not URL-resolved). Hard links use link(2) against the destination.
- `scripts/gen-unsafe-fixtures.py`: writes `Tests/Fixtures/unsafe/*.tar` + `unsafe-archives.json`; each case is run through a real `extractall(filter="data")` (umask pinned 0o022) to record the refusal or the tree manifest.
- `Tests/TarTests/TarExtractorTests.swift` (251): replays all 10 unsafe cases; compares each committed fixture's tree (specials skipped) against the tarfile oracle recorded in `unsafe-archives.json` (62 entries); checks the fixtures are refused for specials with nothing written. Long names (>255 bytes/component) are skipped, matching tarfile, which cannot write them either.
- `docs/decisions/0006-safe-extraction.md`: the two-phase design, mode/mtime rules, and why dirs/symlinks get fixed 0o755.

## M5 progress

- `Sources/Tar/TarHeaderEncode.swift` (149): `encode(format:)` + `writeStringField`/`writeNumericField`/`writeBase256`/`writeBytes`, moved out of `TarHeader.swift` (now 290 lines).
- `writeBase256` sign-extends negatives to fill the field width (Go uses arithmetic right shift on `int64`); negative mtime now encodes as `FF…FB`, matching `tarfile` and Go.
- `Sources/Tar/TarWriter.swift` (354): `TarWriter(format:).encode(_:) -> [UInt8]`; pax extension headers (`././@PaxHeader`, type `x`) for long/non-ASCII names, long link names, and numeric fields that do not fit octal; GNU `L`/`K` long-name records; negative GNU numerics as base-256; checksum always octal. ustar writes non-ASCII names raw into the 100-byte field and truncates fractional mtime, matching `tarfile`'s ustar mode.
- `Tests/TarTests/TarWriterTests.swift` (248): `testFixtureRoundTrip` writes the per-format-fitting fixture entries and compares metadata to `manifest.json`; `testSeededRoundTrip` round-trips 1,000 seeded sets per format (ustar/pax/gnu). Both pass.
- `Sources/Tar/VerifySample.swift` (146): shared canonical entry set + `verifySampleArchiveBytes(format:)` + `verifySampleKeptEntries(format:)` + `verifySampleEffectiveMtime(_:format:)`, used by both the generator and the sync test so the committed samples cannot drift from the writer.
- `scripts/gen-verify-sample.swift`: writes `verify-sample-{ustar,gnu,pax}.tar` + `verify-manifest.json` from the shared set. Committed samples: ustar 5, gnu 8, pax 8 entries.
- `scripts/gen-fixtures.py --verify`: reads the committed samples back with Python `tarfile` and checks every entry against the manifest (21 entries, OK).
- `Tests/TarTests/TarVerifySampleTests.swift` (2): regenerates the archive bytes and manifest from the library and fails if the committed files drift.
- `Sources/Tar/TarStreamWriter.swift` (129): `TarStreamWriter(format:)` with `beginEntry`/`writeContentPiece`/`endEntry`/`finish` (+ `writeEntry` convenience). Reuses `TarWriter.appendEntryHeader` for byte-identical headers; content is fed in pieces and padded to a 512-byte boundary in `endEntry`. Misuse (size mismatch, wrong order) is an error, never corruption.
- `Tests/TarTests/TarStreamWriterTests.swift` (9): parity with the one-shot writer at piece sizes 1/3/511/512/513/1024, `writeEntry` parity, reader round-trip, and five misuse-error cases.
- Full suite: 71 tests, 0 failures. `scripts/check.sh` OK.

## M4 conformance (all green)

- Parity: streaming == one-shot for every fixture and Go archive at every chunk size 1…64.
- Memory: 1 GB archive streamed, peak bytes held under 16 MiB (54 s).
- Limits: `maxPAXRecordSize`, `maxNameLength`, `maxEntryCount`, `maxTotalSize` each stop a hostile archive with its error.
- Fuzz: 5,000 mutated archives (default), every input reads or errors, no crash or hang (5.7 s).
- Full suite: 58 tests, 0 failures (141.9 s). `scripts/check.sh` OK.

## Needs the Maintainer

- Nothing yet.

## Log

- 2026-12-12: M8: README API guide + 7 example tests (incl. tested .tar.gz round-trip) + CHANGELOG.
- 2026-12-12: M7 performance: benchmark script, Python comparison, docs/PERF.md, quick mode in check.sh.
- 2026-12-12: M6 complete: fixture-tree oracle (62 entries), Linux stat fix, 74 tests.
- 2026-12-12: M6 fixture-tree oracle test (62 entries), long-name skip; pushed `0c20df1`.
- 2026-12-12: M6 safe extraction: `TarExtractor` + error enum, `gen-unsafe-fixtures.py`, 10 case archives, tree test; pushed `ce57ebe`.
- 2026-12-12: M5 streaming writer (`TarStreamWriter`) + 9 tests; M5 done (71 tests).
- 2026-12-12: M5 verify-sample: shared entry set, generator, committed samples + manifest, `--verify`, sync test (62 tests).
- 2026-12-12: M5 writer round-trip tests (fixture + 1,000 seeded sets per format); ustar non-ASCII + fractional-mtime fix.
- 2026-12-12: M5 one-shot writer (ustar/pax/gnu) + encode split + base-256 fix; pushed `65b44cf`.
