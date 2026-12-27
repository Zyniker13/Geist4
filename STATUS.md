# Status

- **Current milestone:** M2 (LZMA2 decoding) — in progress, decoder working, 17/22 good files decode.
- **Last done:** M2 one-shot decode API (`XZLibrary.decode` in `Sources/XZ/Decoder.swift`) parses the container, decodes each Block's LZMA2 data, applies delta filters, and verifies the per-Block integrity check. Fixed the check position: the Compressed Data is padded to a multiple of four bytes and the check follows the padding (reference `block_decoder.c` SEQ_PADDING then SEQ_CHECK), so check offset = block data + length + `((4 - length % 4) % 4)`. 17 of 22 good reference files now decode byte-for-byte against the reference tool. 43 unit tests green.
- **Next step:** finish M2's remaining good files and wire the harness. Remaining good-file failures: (1) BCJ filters — good-1-arm64-lzma2-1/2.xz (filter 0x0A) and good-1-empty-bcj-lzma2.xz (filter 0x05) need BCJ filter support (the BCJ ids are 0x04-0x0B; M2's "every good file decodes" requires them); (2) good-1-delta-lzma2.tiff.xz fails in the LZMA2 decode at offset 18 (a single large LZMA chunk, pb=0, 929138 bytes out) and good-1-3delta-lzma2.xz mismatches — both delta-chain files, so check the delta decode and the LZMA2 path for pb=0 / large outputs. Then wire `ConformanceHarnessTests` to `XZLibrary.decode`, classify ok/error/unsupported, and empty `expected-failures.txt`.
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
