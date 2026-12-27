# Status

- **Current milestone:** M1 (the container) — nearly done.
- **Last done:** M1 container parser: variable-length integers (VLI), integrity checks (CRC32, CRC64, SHA-256 with standard vectors), stream header/footer parse and validate, block header parse with filter flags, index (records + CRC32 + padding), Stream Padding validation, concatenated streams. 16 section-named container tests, 9 VLI tests, 4 checksum tests. The parser handles 19 good reference files and rejects the bad ones whose corruption is in the container; the bad files whose corruption is in the LZMA2 data or check value are M2's job.
- **Next step:** finish M1 (verify every reference file's container parses or fails as its README says), then M2 (LZMA2 decoding).
- **Blocked on:** nothing.

## Starting pass counts (M0)

- Conformance harness: **0/298 passing** (98 reference test files + 200 fixtures). The decoder is a stub at M0, so every case fails and all 298 are listed in `Tests/Conformance/expected-failures.txt`. The list only ever shrinks.
- Unit tests: 2 passing (the skeleton test and the conformance harness test).

## M1 deliverables

- `Sources/XZ/VLI.swift`: variable-length integers (spec 2.1.1.5), encode and decode with the most-compact-form and nine-byte limits.
- `Sources/XZ/Checksum.swift`: CRC32 (reflected, init/final inversion), CRC64 (reflected CRC-64/XZ), SHA-256 (FIPS 180-4), matching the reference.
- `Sources/XZ/Container.swift`: `ContainerParser` with `parseStreamHeader`, `parseStreamFooter`, `parseBlockHeader`, `parseIndex`, `parseStream`, `parseStreams`; types `CheckType`, `BlockHeader`, `IndexRecord`, `Index`, `StreamFooter`, `Stream`.
- `Tests/XZTests/VLITests.swift`, `ChecksumTests.swift`, `ContainerTests.swift`: section-named tests for each rule.

## Needs the Maintainer

- Nothing yet.

## Log

- 2026-12-27: M1 container parser done: VLI, checksums (CRC32/CRC64/SHA-256), stream header/footer, block header, index, padding, concatenated streams; 29 unit tests green.
- 2026-12-27: M0 done: package, check.sh, build-reference.sh, CI, vendored XZ Utils v5.8.5, expected.json, make-fixtures.sh + 200 fixtures, conformance harness (0/298 passing).
- 2026-12-27: repository set up with README, AGENTS, ROADMAP, and STATUS.
