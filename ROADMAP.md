# Roadmap

Goal: `swift-xz` 0.1.0 is a dependency-free Swift library (5.10+, macOS 13+, iOS 16+, and Linux) that decodes and encodes `.xz` files and raw LZMA2 streams exactly as the xz file format specification (version 1.2.1) and the reference implementation define them, streaming in both directions, with identical results on every platform.

Fixed choices:
- Swift Package Manager only, with one library product, `XZ`, and an MIT license.
- No dependencies outside the Swift standard library and Foundation: no liblzma, no `Compression` framework, and no C code in the product.
- The specification is "The .xz File Format", version 1.2.1, from the XZ Utils project, plus the LZMA and LZMA2 behavior of the reference implementation, which no separate document pins: write what you learn from it in `docs/SPEC.md` in your own words, and cite sections by number. The CRC32, CRC64, and SHA-256 integrity checks are in the library (SHA-256 written from FIPS 180-4).
- The reference implementation, XZ Utils, at its latest stable release when M0 starts, vendored under `vendor/xz/` with `SOURCE.md` naming the release, the commit, its checksum, and the licenses of the files taken (the liblzma and `xz` sources are 0BSD). Take the sources from the project's git tag, never from a release tarball, and never from 5.6.0 or 5.6.1 (the releases whose tarballs carried a backdoor in 2024); record the tag's commit and that you checked it. Its C sources are test tooling only: `scripts/build-reference.sh` builds the `xz` command-line tool with the runner's C compiler (no setup action) into a scratch folder. They are never part of a product.
- Filters: LZMA2 in 0.1.0, plus the delta filter. The branch/call/jump filters (x86, ARM, ARM64, and the rest) and LZMA1 `.lzma` files come after 0.1.0; a file that uses one gives a clear "unsupported" error naming the filter, never a wrong result.
- Streaming: the decoder takes input in chunks of any size and hands out output as it is ready, with the same result as the one-shot call; the encoder takes input in chunks, supports flush (a block boundary) and finish, and works within its dictionary plus one block of input. Multiple streams in one file, stream padding, and the index are handled as the specification says.
- Encoder presets 0 to 9 and the extreme flag, with the reference's meaning for dictionary size and match finder. The output need not match the reference byte for byte; it must decode with the reference tool to the same bytes.
- `scripts/check.sh` runs exactly what CI runs (`ubuntu-latest` and `macos-latest`, free on public repositories). It runs `swift test` through `scripts/run-bounded.py`.
- Safe by default: a malformed file is an error with the byte offset and the rule it breaks, never a crash or a hang, and limits on memory (the dictionary size a file may ask for), output size, and output-to-input ratio stop hostile files, each with a test.

Oracles:
- **The reference test files.** The vendored `tests/files/` of XZ Utils: every `good-*` file must decode to the content its README describes (and the reference tool gives), every `bad-*` file must fail with an error for the rule its README names, and every `unsupported-*` file must give the unsupported error. Record each in `Tests/Conformance/expected.json`, with the README's description beside it.
- **Fixtures made by the reference tool.** `scripts/make-fixtures.sh` uses the built `xz` tool to compress a committed set of inputs (text, binary, random, all-zero, repetitive, empty, one byte, and sizes around block and chunk boundaries) at presets 0, 1, 6, and 9, with and without the extreme flag, with each check type (none, CRC32, CRC64, SHA-256), as several blocks, and as several concatenated streams with padding, and commits them with a `manifest.json`. The decoder must read every one.
- **Cross-checks of the encoder.** For every fixture input, preset, and check type, plus 1,000 seeded random inputs, the library's output is tested with `xz -t` and decoded with `xz -d` from `check.sh`, and must give back the input. A test checks that preset 6 output is within 5% of the reference tool's size on the text inputs.
- **The specification.** Each part is a test with its section in the name: the stream header and footer, the block header and its filter flags, variable-length integers, padding rules, the index and its CRC32, the check types, LZMA2 chunk headers and dictionary and state resets, the LZMA range decoder, literal and match coding, and the delta filter.
- **Malformed files.** Beyond the reference's `bad-*` files, a hand-written list in `Tests/Fixtures/bad-files.json`, each built by a committed script with its exact error: a wrong magic, a stream footer that disagrees with the header, a backward size past the start, an index whose record count or sizes disagree with the blocks, a block whose uncompressed size disagrees with its header, a non-zero padding byte, an LZMA2 chunk that resets nothing after a dictionary reset was needed, a match distance past the dictionary, a dictionary size past the memory limit, and truncation at every stage.
- **Fuzzing.** 100,000 mutated files (seeded) never crash or hang, and every round trip of seeded random input gives back the input; record the run in `docs/FUZZ.md`.

Cases expected to fail for now are listed in `Tests/Conformance/expected-failures.txt`, one file and reason per line, and are never skipped silently. The harness fails on any failing case the list doesn't name, and on any listed case that passes, so the list only ever shrinks.

## M0: Skeleton, data, and CI
Package `XZ`, `scripts/check.sh` (with `scripts/run-bounded.py`), `scripts/build-reference.sh`, `.github/workflows/ci.yml` (actions pinned to SHAs, `contents: read`), the vendored reference sources and test files with `SOURCE.md`, `expected.json`, `scripts/make-fixtures.sh` and its committed output, and a harness that prints the pass count. Every case fails at first, so list them all.
Done when: `scripts/check.sh` passes locally and on CI, and `STATUS.md` records the starting pass counts.

## M1: The container
Stream header and footer, block headers, variable-length integers, the index, padding, concatenated streams, and the integrity checks, with stored LZMA2 chunks only.
Done when: section-named unit tests cover each rule, every reference file's container parses (or fails as its README says), and every check type is verified.

## M2: LZMA2 decoding
The range decoder, LZMA literal and match coding, LZMA2 chunks with their resets, and the delta filter.
Done when: every `good-*` file and every fixture decodes one-shot to its content, every `bad-*` and `unsupported-*` file and every entry in `bad-files.json` gives its error, and `expected-failures.txt` is empty.

## M3: Streaming decoder and limits
Done when: streaming equals one-shot for every reference file and fixture at every chunk size from 1 to 64, a release-mode executable run from `check.sh` decodes a generated 1 GB file with peak memory (from `getrusage`, bytes on macOS and KiB on Linux) under the dictionary size plus 16 MiB over its baseline, and each limit stops a hostile file with its error.

## M4: Encoder
LZMA2 encoding with the reference's match finders (hash chains and binary trees, described in your own words), presets 0 to 9 and extreme, all check types, several blocks, and streaming input with flush and finish.
Done when: every encoder cross-check case passes `xz -t` and decodes to its input, the size check holds, and streaming and one-shot output decode to the same bytes for every fixture input at chunk sizes 1, 7, 64, and 65,536.

## M5: Fuzzing and performance
Done when: the fuzz run is recorded with zero crashes and hangs, `docs/PERF.md` records release-mode numbers against the built reference tool on the same machine, decoding runs at no less than a third of its speed, and decode time grows no more than 2.2 times when the input doubles.

## M6: Documentation and 0.1.0
README API guide (one-shot and streaming, decoding and encoding, presets, check types, limits, errors, and pairing with a tar library for `.tar.xz`) with every example run by a test, and `CHANGELOG.md`.
Done when: the tag is pushed on a commit whose CI is green on both platforms, and `expected-failures.txt` is still empty. Then list "Move to BITS-Freeware" under Needs the Maintainer.
