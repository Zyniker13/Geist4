# Status

- **Current milestone:** M2 (reader) — done, pending push + CI.
- **Last done:** M2 — reader: ustar, v7, GNU long-name/long-link, pax `x`/`g`, hard links, padding, end-of-archive, format narrowing, bad archives.
- **Next step:** push, confirm CI green, then M3 (sparse files).
- **Blocked on:** nothing.

## M2 progress (done)

- `Sources/Tar/TarReader.swift`: stateful block-walker mirroring Go `Next()`, `readHeader`, `handleRegularFile`, `readSpecialFile`, `mergePAX`, and format narrowing.
- `Sources/Tar/TarHeader.swift`: UTF-8-lossy string decode, GNU atime/ctime → USTAR-prefix fallback (golang.org/issues/12594, /21005), unconditional prefix join, `isASCII`.
- `Sources/Tar/TarReaderPAX.swift`: PAX `x`/`g` record parse and merge; global records reported on the `g` entry only.
- `Tests/TarTests/TarReaderConformanceTests.swift`: field-level conformance vs `expected.json` (Go) and `manifest.json` (fixtures), plus `testBadArchives`.
- `Tests/Fixtures/bad-archives.json`: the 8 invalid-header archives and their expected `malformed` messages.
- `docs/decisions/0003-m2-reader.md`.

## Conformance (M2, all green)

- `testGoConformance`: 49 entries compared, 1 truncation skipped (`pax-path-hdr.tar`), 8 sparse skipped.
- `testFixtureConformance`: 79 entries compared.
- `testBadArchives`: 8 checked, each throws its recorded `malformed` message.
- `expected-failures.txt`: 8 lines, all `sparse (M3)`.
- Full suite: 42 tests, 0 failures.

## Needs the Maintainer

- Nothing yet.

## Log

- 2026-12-11: M1 header decoder + decision 0002 (`1f92943`).
- 2026-12-11: M1 header unit tests, 35/35 (`40ebc5e`).
- 2026-12-11: M1 header conformance, checksum-scan walk (`d39d3d7`).
- 2026-12-11: M2 reader + conformance + bad archives + decision 0003 (pending push).
