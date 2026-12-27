# 0009: M1 walks Blocks by the Index's Unpadded Size

## Context

The .xz container parser (M1) must find each Block's extent to parse the
Block Headers and reach the Index. A Block Header may carry a Compressed Size,
but when it does not, the Block's data runs until the next Block Header or the
Index, and the boundary is not in the header.

An earlier approach scanned the compressed data byte by byte for the next
plausible Block Header. That was fragile: random data bytes could be mistaken
for a header, so some malformed files parsed when they should have been
rejected, and the scan was O(n) per Block with a per-position header parse.

## Decision

Parse the Index first, then walk the Blocks using each Index record's
Unpadded Size. The Index record's Unpadded Size is exactly the Block's header
size plus the check size plus the compressed size (spec 2.4.1.2, confirmed
against `lzma_block_unpadded_size` in the vendored liblzma: `container_size =
header_size + check_size`, `unpadded = container_size + compressed`). Each
Block's footprint is its Unpadded Size rounded up to a multiple of four bytes.

The Index is located from the Stream Footer's Backward Size, so its position is
known before the Blocks are walked. Walking with the Unpadded Sizes needs no
scanning, cannot be fooled by data bytes, and validates the container: the
Blocks must end exactly where the Index starts, and a Block Header's Compressed
Size (when present) must agree with the Index's Unpadded Size.

## Consequences

- The container parser is deterministic and free of heuristics: it parses every
  good reference file and rejects every bad file whose corruption is in the
  container.
- The check size is part of a Block's footprint. The Integrity Check bytes sit
  after the compressed data within the Block, before the padding. Where exactly
  the check bytes fall inside the Block is an M2 concern (decoding and verifying
  the check); M1 only needs the total footprint, which the Unpadded Size gives.
- A Block Header whose Compressed Size disagrees with the Index is rejected.
- Some bad files whose corruption is subtle (non-null Block padding,
  internally-consistent but wrong Unpadded Sizes, filter-property values, huge
  Uncompressed Sizes that overflow) parse at the container level and are
  rejected in M2 or by the conformance harness against the reference tool. This
  is recorded in `Tests/XZTests/ContainerConformanceTests.swift`.
