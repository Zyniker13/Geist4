# Status

- **Current milestone:** M2 (reader)
- **Last done:** M1 — header decoder + unit tests + conformance (2026-12-11).
- **Next step:** M2 — reader: ustar, v7, GNU long-name/long-link, pax `x`/`g`, hard links, padding, end-of-archive, `Next()` format narrowing.
- **Blocked on:** nothing.

## M1 progress (done)

- `Sources/Tar/TarHeader.swift`: `TarHeader.decode(_ block:)` — every field's offset and width, octal and base-256 numbers (positive and negative), checksum accepted signed or unsigned, ustar `prefix`+`name` join, type flags, and `TarFormat` (v7/ustar/pax/gnu/star) detected from magic and version.
- `Tests/TarTests/TarHeaderTests.swift`: 35 section-named unit tests, one per rule, naming the POSIX/GNU/Go source.
- `Tests/TarTests/TarHeaderConformanceTests.swift`: checksum-scans every 512-byte block in all 4 fixtures and 39 Go archives; every header block decodes, and each entry's detected format is a superset of the oracle's.
- `docs/decisions/0002-m1-header-decoder.md`.

## Conformance walk (M1)

A block is a header iff its checksum validates (not all zero, octal checksum field, stored value equals the unsigned or signed sum). Data blocks essentially never validate, so the scan reaches PAX `x`/`g` and GNU `L`/`K` blocks without a reader and is immune to the sparse-file problem (a sparse header's `size` is the logical size, not the stored data length). Oracle entry count = header blocks minus `x`, `L`, `K` (the blocks that merge into the following entry); `g` blocks are counted. Verified: 98 headers across 37 Go archives, entry counts match the oracle for all 30 archives with entries.

## Needs the Maintainer

- Nothing yet.

## Log

- 2026-12-11: M1 header decoder + decision 0002 (`1f92943`).
- 2026-12-11: M1 header unit tests, 35/35 (`40ebc5e`).
- 2026-12-11: M1 header conformance, checksum-scan walk (`d39d3d7`).
