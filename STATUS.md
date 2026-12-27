# Status

- **Current milestone:** M2 (LZMA2 decoding) — in progress, decoder working.
- **Last done:** M2 LZMA2 decoder now decodes range-coded chunks correctly, verified byte-for-byte against the reference tool on good-1-lzma2-1.xz, good-1-lzma2-2.xz (multi-chunk with a 0xA0 state reset), good-1-lzma2-4.xz, and good-2-lzma2.xz (uncompressed). Three bugs fixed this round, each found by a differential probe against the vendored liblzma: (1) `copyMatch`/`dictGet` had an off-by-one — the reference copies from `pos - distance - 1`, not `pos - distance`; (2) the literal state transitions `updateLiteralMatched`/`updateLiteral` used the wrong threshold — `STATE_LIT_SHORTREP` is 9, not 6; (3) LZMA2 chunks with control 0xA0-0xBF (state reset, old properties) must recreate the LZMA decoder to reset its probabilities and repeat distances. 43 unit tests green.
- **Next step:** wire the one-shot decode API (container -> per-block LZMA2 -> verified output) and drive the conformance harness: every `good-*` file and fixture decodes to its content, every `bad-*`/`unsupported-*` file gives its error, and `expected-failures.txt` is emptied. Then verify the integrity check (CRC32/CRC64/SHA-256) against the decoded data.
- **Blocked on:** nothing.

## Starting pass counts (M0)

- Conformance harness: **0/298 passing** (98 reference test files + 200 fixtures). The decoder is a stub at M0, so every case fails and all 298 are listed in `Tests/Conformance/expected-failures.txt`. The list only ever shrinks.
- Unit tests: 2 passing (the skeleton test and the conformance harness test).

## M2 state

- `Sources/XZ/RangeDecoder.swift`: the range coder (normalize, decodeBit, decodeBitTree). Reset probability is a LZMA-level concern (1024); the decoder takes probabilities as inputs.
- `Sources/XZ/LZMADecoder.swift`: literals (normal and matched), simple and repeated matches, length decoder (choice/choice2/low/mid/high), distance decoder (slot/posSpecial/direct/align). lc/lp/pb from the properties byte.
- `Sources/XZ/LZMA2Decoder.swift`: chunk decoder (control byte, dictionary reset, properties, uncompressed and LZMA chunks) and `LZMAProps`.
- `Sources/XZ/Container.swift`: `Stream.blockData` gives each Block's compressed-data offset and length for the decoder.

## Needs the Maintainer

- Nothing yet.

## Log

- 2026-12-27: M2 in progress: range decoder, LZMA decoder, LZMA2 chunk decoder; uncompressed chunks decode end-to-end; LZMA chunk path decodes the first 10 bytes then diverges on a distance bit (clue above). 43 unit tests green.
- 2026-12-27: M1 done: container parser (VLI, checksums, header/footer, block header, index, padding, concatenated streams); all good reference files parse, container-bad files rejected; 35 unit tests green.
- 2026-12-27: M0 done: package, check.sh, build-reference.sh, CI, vendored XZ Utils v5.8.5, expected.json, make-fixtures.sh + 200 fixtures, conformance harness (0/298 passing).
- 2026-12-27: repository set up with README, AGENTS, ROADMAP, and STATUS.
