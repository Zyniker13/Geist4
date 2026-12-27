# Status

- **Current milestone:** M2 (LZMA2 decoding) — in progress.
- **Last done:** M2 foundation: range decoder (7 tests), LZMA decoder (literals, matches, repeats, length/distance), LZMA2 chunk decoder (uncompressed chunks decode correctly end-to-end; e.g. good-2-lzma2.xz and good-1-check-none.xz decode to "Hello\nWorld!\n"). Container parser now exposes each Block's compressed data (`Stream.blockData`). Fixed the LZMA reset probability (must be `bitModelTotal/2` = 1024, not 2048) and the direct-bit decode (`rc_direct`). 43 unit tests green.
- **Next step:** finish the LZMA (range-coded) chunk path. It decodes the first 10 bytes of good-1-lzma2-1.xz correctly, then diverges. A C probe added to the vendored lzma_decoder.c (gated on -DXZ_PROBE, since removed) showed the reference's range state diverges from mine starting at the SECOND symbol: the reference's first match has len=3 and dist_slot symbol=14, while mine produces len=2 and symbol=4 (dist 5 instead of 6). The reference's dict.pos starts at LZ_DICT_INIT_POS=576 (verified: does NOT affect lc=3/lp=0/pb=2 literal context or pos_state). My range decoder init matches the reference exactly (code=261bca46, range=ffffffff at init). The divergence is a range-state accumulation in the literal/match probability updates or a normalize that shifts a different byte; the reference's code at the second symbol is my code shifted by one normalize. Next: bisect by decoding good-1-lzma2-1.xz with each early symbol forced to the reference's value, or diff the reference's per-symbol code/range (re-add the -DXZ_PROBE probe) against a per-symbol dump from my decoder, to find the first symbol where code/range diverges. Then wire the one-shot decode API and drive `expected-failures.txt` to empty.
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
