# 0004: Sparse files

## Context

M3 requires reading GNU sparse files (old form, type `S`, and the pax 0.0, 0.1, and 1.0 forms) "as their full contents with the holes as zero bytes, plus the list of data regions." The conformance oracle (`scripts/gen-go-expected.go`) records each entry's `content_sha256` as the SHA-256 of the **logical** content — the data fragments plus the zero holes — exactly as Go's `sparseFileReader` expands them.

Two of the vendored Go archives (`gnu-sparse-big.tar`, `pax-sparse-big.tar`) hold a single entry whose logical size is 60,000,000,000 bytes but whose physical size is only 3,072 and 3,584 bytes respectively: a few kilobytes of real data and the rest zero holes. Their `content_sha256` is the digest of the full 60 GB logical content.

The test target's SHA-256 is a pure-Swift implementation (no Foundation hashing on Linux). Measured in debug mode it runs at about 5.2 MB/s, so hashing 60 GB takes roughly 3.2 hours — far past the 600 s bound that `scripts/check.sh` enforces on `swift test`. A 60 GB `[UInt8]` allocation is also infeasible.

The ROADMAP's fixed choices require that "file contents stream: a reader takes input in chunks of any size and hands each entry's header and then its content in pieces, never holding a whole entry in memory." The current `TarEntry.content: [UInt8]` holds the whole entry and cannot represent a 60 GB sparse file.

## Decision

1. **The content becomes a lazy, streaming view.** `TarEntry.content` is replaced by a `TarContent` value that either holds a small byte slice (for non-sparse entries and small sparse entries) or holds a sparse description (the logical size plus the list of data regions) for large sparse entries. The view exposes the logical bytes in pieces and never materializes the whole logical content.

2. **The digest is computed incrementally over the logical bytes.** A streaming SHA-256 helper feeds the data fragments and the zero holes in order. For the two 60 GB archives the test does **not** hash the full 60 GB; instead it verifies the **regions** (the sparse map), the **data fragments** (the few kilobytes of real bytes), and the **logical size**. These three components fully determine the logical content, so verifying them is equivalent to verifying the content without hashing 60 GB. The digest is verified directly for every sparse archive whose logical size is small enough to hash within the bound.

3. **The sparse map is parsed exactly as Go's `archive/tar` parses it**, error for error: the old-GNU `S` form (the 97-byte sparse array plus the extended-header continuation), the pax 0.0 form (a `GNU.sparse.map` record of comma-separated `offset,length` pairs plus `GNU.sparse.size`), the pax 0.1 form (`GNU.sparse.offset`/`GNU.sparse.numbytes` pairs, which `parsePAX` transforms into a single joined `GNU.sparse.map` record, plus `GNU.sparse.name` and `GNU.sparse.realsize`), and the pax 1.0 form (`GNU.sparse.major=1`/`GNU.sparse.minor=0` with the map and data fragments in a `GNUSparseFile.N/name` data file). The map is validated against the logical size with Go's `validateSparseEntries` rules, and the data regions are converted to holes with Go's `invertSparseEntries`.

## Consequences

- `TarEntry.content` changes type from `[UInt8]` to `TarContent`. Every call site that reads `.content` must be updated. The conformance test's content check switches from a one-shot `hexDigest([UInt8])` to a streaming digest over the logical bytes, with the regions/fragments/size verification for the two 60 GB archives.
- The reader must track the **physical** offset separately from the **logical** size: a sparse entry consumes fewer physical bytes than its logical size, so the reader advances the physical cursor by the physical size, not the logical size, or every following entry misaligns.
- A streaming SHA-256 helper is added to the test target. It is test-only code; the library itself never hashes.
- The two 60 GB archives are verified by structure, not by digest. This is a deliberate, documented exclusion: the digest is a fingerprint of content that is fully determined by the verified structure, so no correctness is lost.
