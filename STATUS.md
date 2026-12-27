# Status

- **Current milestone:** M2 (LZMA2 decoding) — in progress.
- **Last done:** M2 foundation: range decoder (7 tests), LZMA decoder (literals, matches, repeats, length/distance), LZMA2 chunk decoder (uncompressed chunks decode correctly end-to-end; e.g. good-2-lzma2.xz and good-1-check-none.xz decode to "Hello\nWorld!\n"). Container parser now exposes each Block's compressed data (`Stream.blockData`). Fixed the LZMA reset probability (must be `bitModelTotal/2` = 1024, not 2048) and the direct-bit decode (`rc_direct`). 43 unit tests green.
- **Next step:** finish the LZMA (range-coded) chunk path. It decodes the first 10 bytes of good-1-lzma2-1.xz correctly, then diverges: the first match's distance decodes as 5 instead of 6 because the 6th bit of the dist_slot bittree flips (symbol 68 vs 69). Clue: at the dist_slot the range state is code=0x50de05 range=0x465b000 pos=16; the divergence is a range-state accumulation from the literal/match probability updates, so check which probability variable each literal/match updates (matched-literal sections, pos_state for low/mid length trees) against the reference. Then wire the one-shot decode API and drive `expected-failures.txt` to empty.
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
