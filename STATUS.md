# Status

- **Current milestone:** M2 (LZMA2 decoding) — in progress, harness wired, 272/298 conformance cases pass.
- **Last done:** M2 two decisive LZMA2 fixes found by differential probes against the vendored liblzma: (1) the LZMA decoder's repeat distances `rep0`-`rep3` must initialize to **0**, not `UINT32_MAX` (reference `lzma_decoder.c` sets `coder->rep0 = 0` etc.); this fixed the 16 `all-zero-*` fixtures and unblocked the delta files. (2) the delta filter's history `pos` **decrements** from 0 (wrapping), it does not increment — matching the reference `decode_buffer`'s `history[pos-- & 0xFF]`. Both delta-chain good files now decode byte-for-byte against the reference. 272 of 298 conformance cases pass; `expected-failures.txt` lists the 26 remaining. 43 unit tests green, check.sh green.
- **Next step:** clear the 26 remaining failures, in this order of value: (1) **BCJ filters** for `good-1-arm64-lzma2-1/2.xz` (0x0A) and `good-1-empty-bcj-lzma2.xz` (0x05) — implement the BCJ byte transforms (arm64.c, powerpc.c, x86.c in vendor/xz/src/liblzma/simple/). (2) **raw LZMA streams** (`.lz`/`.lzma`, 11 good files) — decode a raw LZMA2/LZMA1 stream with no xz container. (3) **unsupported classification** for `unsupported-check.xz` (check id 0x02), `unsupported-block_header.xz`, `unsupported-1-v234.lz`, and `bad-1-powerpc-1.xz`. (4) the 8 `bad-*` files whose corruption the decoder does not yet detect (`bad-1-lzma2-2/7/11`, `bad-1-index-huge-uncomp`, `bad-2-index-1/2`, `bad-2-compressed_data_padding`, `bad-3-index-uncomp-overflow`). Then empty `expected-failures.txt`.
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
