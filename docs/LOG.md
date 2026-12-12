# Log

Older log lines moved out of `STATUS.md` (kept there under 60 lines). Newest first.

- 2026-12-12: M4 streaming reader + limits + parity + 1 GB memory + seeded fuzz (`0b320f9`).
- 2026-12-12: M3 sparse files + decision 0004 (`9dbb2aa`).
- 2026-12-11: M2 reader + conformance + bad archives + decision 0003.
- 2026-12-11: M1 header decoder + decision 0002 (`1f92943`).
- 2026-12-11: M1 header unit tests, 35/35 (`40ebc5e`).
- 2026-12-11: M1 header conformance, checksum-scan walk (`d39d3d7`).
- 2026-12-11: M0 harness + `expected-failures.txt` + starting pass counts (0/43) (`3747c0a`).
- 2026-12-11: vendored Go conformance archives + generated `expected.json` + decision 0001 (`d7f4228`).
- 2026-12-11: fixture generator + committed tar fixtures (`9b693ac`).
- 2026-12-11: `Tar` package skeleton, `check.sh`, CI (`c750b84`).
- 2026-12-11: repository set up with README, AGENTS, ROADMAP, and STATUS.

## M0 starting pass counts

Reader is a stub (`TarReader.read` throws `TarError.notImplemented`), so every archive fails. The harness loads all 43 archives and prints the pass count per source and per format; `expected-failures.txt` lists all 43, so the run is green and the list only ever shrinks.

```
fixtures: 0/4 passing
go:       0/39 passing
by format:
  GNU: 0/12, PAX: 0/10, USTAR: 0/5, <unknown>: 0/3,
  empty: 0/1, gnu: 0/1, pax: 0/1, ustar: 0/1, unknown: 0/9
```

## M5 (writer) — moved from STATUS.md, 2026-12-12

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

## M4 conformance (all green) — moved from STATUS.md, 2026-12-12

- Parity: streaming == one-shot for every fixture and Go archive at every chunk size 1…64.
- Memory: 1 GB archive streamed, peak bytes held under 16 MiB (54 s).
- Limits: `maxPAXRecordSize`, `maxNameLength`, `maxEntryCount`, `maxTotalSize` each stop a hostile archive with its error.
- Fuzz: 5,000 mutated archives (default), every input reads or errors, no crash or hang (5.7 s).
- Full suite: 58 tests, 0 failures (141.9 s). `scripts/check.sh` OK.

## Log (older, moved from STATUS.md)

- 2026-12-12: M5 streaming writer (`TarStreamWriter`) + 9 tests; M5 done (71 tests).
- 2026-12-12: M5 verify-sample: shared entry set, generator, committed samples + manifest, `--verify`, sync test (62 tests).
- 2026-12-12: M5 writer round-trip tests (fixture + 1,000 seeded sets per format); ustar non-ASCII + fractional-mtime fix.
- 2026-12-12: M5 one-shot writer (ustar/pax/gnu) + encode split + base-256 fix; pushed `65b44cf`.
