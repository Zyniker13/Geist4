# M1: the header block decoder

## Context

M1 ("Header fields") is the 512-byte header block: every field's offset and width,
octal numbers with their space or NUL terminators, base-256 numbers (the high bit
set) both positive and negative, the checksum computed both signed and unsigned as
readers must accept either, the ustar `prefix` and `name` join, the type flags, and
telling v7, ustar, GNU, and pax archives apart by their magic and version.

The conformance oracles (`manifest.json` for fixtures, `expected.json` for Go
archives) record the *merged* entries — the fields after PAX `x`/`g` records and GNU
long-name records are applied. But M1 is only the header block decoder; the merging
of those records is M2. So a raw header block for a PAX entry carries a truncated
name and placeholder numerics, while the oracle records the merged values. The two
cannot be compared field-for-field at M1.

## Decision

M1 delivers a pure header block decoder, `TarHeader.decode(_ block: [UInt8])`, that
parses one 512-byte block into its fields and detects its format. It does not read
content, does not walk the archive, and does not merge PAX or GNU records.

M1's conformance check ("every fixture header and every Go archive header decodes to
its expected fields") is satisfied by:

1. Section-named unit tests that cover each rule with the source and section in the
   test name: field offsets and widths, octal with space and NUL terminators,
   base-256 positive and negative, the checksum accepted signed or unsigned, the
   ustar `prefix` + `name` join, the type flags, and format detection by magic and
   version.
2. A conformance test that walks every 512-byte header block in every fixture and Go
   archive and verifies each block decodes without error (checksum valid, every
   field parses) and that the detected format matches the oracle's format for that
   archive.

The field-for-field comparison of decoded entries against the oracles (name, size,
mode, uid, gid, mtime, typeflag, linkname) happens at M2, when the reader merges the
PAX and GNU records and produces the entries the oracles record. M1 proves the
decoder is correct on every header block; M2 proves the reader produces the right
entries.

## Consequences

- The header decoder is a pure function on 512 bytes, trivially testable in
  isolation and reusable by the M2 reader.
- The M1 conformance check is a necessary but not sufficient condition for M2; the
  per-field oracle comparison is deferred to M2 on purpose, because the oracles
  record merged entries and M1 does not merge.
- `expected-failures.txt` is not shrunk at M1: the M0 harness still calls
  `TarReader.read`, which is still a stub until M2. The header decoder is exercised
  directly by its own tests and conformance test, not through the harness.
