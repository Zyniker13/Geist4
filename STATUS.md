# Status

- **Current milestone:** M3 (sparse files) — done, pending push + CI.
- **Last done:** M3 — reader: old-GNU `S` (extended sparse headers) and pax 0.0/0.1/1.0, read to full contents with holes as zero bytes plus the data regions; malformed maps throw.
- **Next step:** push, confirm CI green, then M4 (streaming reader and limits).
- **Blocked on:** nothing.

## M3 progress (done)

- `Sources/Tar/TarSparse.swift`: `SparseEntry`, `parseOldGNUSparseMap` (97-byte array + continuation blocks), `parseSparseArray`, `validateSparseEntries`, `invertSparseEntries`, pax 0.1/1.0 map parsers, `expandSparseContent` (clamped, Go-parity bounds).
- `Sources/Tar/TarReaderSparse.swift`: `buildContent` dispatch for `S` and pax sparse; `Sources/Tar/TarReaderContent.swift`: `readContent`, `readSpecialFile`, `parsePAX` (split out of `TarReader.swift`, all files < 400 lines).
- `Sources/Tar/Tar.swift`: `TarContent` (inline bytes or sparse description); a 60 GB entry is never materialized.
- `Tests/TarTests/TarSparseTests.swift`: 8 tests — `parseSparseArray` (incl. non-zero `startIndex` regression), `validateSparseEntries`, `invertSparseEntries`, and an archive-level malformed-map test that throws `malformed("invalid sparse entries")`.
- `docs/decisions/0004-sparse-files.md`.

## Conformance (M3, all green)

- `testGoConformance`: 63 entries compared, 1 truncation skipped, 0 sparse skipped.
- `testFixtureConformance`: 79 entries compared.
- `testBadArchives`: 8 checked, each throws its recorded `malformed` message.
- `expected-failures.txt`: header only (no sparse lines).
- Full suite: 50 tests, 0 failures.

## Needs the Maintainer

- Nothing yet.

## Log

- 2026-12-12: M3 sparse files + decision 0004 (pending push).
