# Status

- **Current milestone:** M5 (writer) — one-shot writer, round-trip tests, and verify-sample all done; streaming writer next.
- **Last done:** M5 verify-sample: shared entry set (`Sources/Tar/VerifySample.swift`), generator (`scripts/gen-verify-sample.swift`), committed per-format samples + manifest, `gen-fixtures.py --verify` (21 entries), and a sync test guarding the samples.
- **Next step:** M5 — streaming writer that takes content in pieces.
- **Blocked on:** nothing.

## M5 progress

- `Sources/Tar/TarHeaderEncode.swift` (149): `encode(format:)` + `writeStringField`/`writeNumericField`/`writeBase256`/`writeBytes`, moved out of `TarHeader.swift` (now 290 lines).
- `writeBase256` sign-extends negatives to fill the field width (Go uses arithmetic right shift on `int64`); negative mtime now encodes as `FF…FB`, matching `tarfile` and Go.
- `Sources/Tar/TarWriter.swift` (354): `TarWriter(format:).encode(_:) -> [UInt8]`; pax extension headers (`././@PaxHeader`, type `x`) for long/non-ASCII names, long link names, and numeric fields that do not fit octal; GNU `L`/`K` long-name records; negative GNU numerics as base-256; checksum always octal. ustar writes non-ASCII names raw into the 100-byte field and truncates fractional mtime, matching `tarfile`'s ustar mode.
- `Tests/TarTests/TarWriterTests.swift` (248): `testFixtureRoundTrip` writes the per-format-fitting fixture entries and compares metadata to `manifest.json`; `testSeededRoundTrip` round-trips 1,000 seeded sets per format (ustar/pax/gnu). Both pass.
- `Sources/Tar/VerifySample.swift` (146): shared canonical entry set + `verifySampleArchiveBytes(format:)` + `verifySampleKeptEntries(format:)` + `verifySampleEffectiveMtime(_:format:)`, used by both the generator and the sync test so the committed samples cannot drift from the writer.
- `scripts/gen-verify-sample.swift`: writes `verify-sample-{ustar,gnu,pax}.tar` + `verify-manifest.json` from the shared set. Committed samples: ustar 5, gnu 8, pax 8 entries.
- `scripts/gen-fixtures.py --verify`: reads the committed samples back with Python `tarfile` and checks every entry against the manifest (21 entries, OK).
- `Tests/TarTests/TarVerifySampleTests.swift` (2): regenerates the archive bytes and manifest from the library and fails if the committed files drift.
- Full suite: 62 tests, 0 failures. `scripts/check.sh` OK.

## M4 conformance (all green)

- Parity: streaming == one-shot for every fixture and Go archive at every chunk size 1…64.
- Memory: 1 GB archive streamed, peak bytes held under 16 MiB (54 s).
- Limits: `maxPAXRecordSize`, `maxNameLength`, `maxEntryCount`, `maxTotalSize` each stop a hostile archive with its error.
- Fuzz: 5,000 mutated archives (default), every input reads or errors, no crash or hang (5.7 s).
- Full suite: 58 tests, 0 failures (141.9 s). `scripts/check.sh` OK.

## Needs the Maintainer

- Nothing yet.

## Log

- 2026-12-12: M5 verify-sample: shared entry set, generator, committed samples + manifest, `--verify`, sync test (62 tests).
- 2026-12-12: M5 writer round-trip tests (fixture + 1,000 seeded sets per format); ustar non-ASCII + fractional-mtime fix.
- 2026-12-12: M5 one-shot writer (ustar/pax/gnu) + encode split + base-256 fix; pushed `65b44cf`.
