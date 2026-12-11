# Go `archive/tar` conformance archives

These archives are the test fixtures from Go's `archive/tar` package,
vendored so the reader can be checked against a second, independent
implementation. They are used as-is and are never edited; to refresh them,
re-copy from the pinned commit below.

- Upstream: `src/archive/tar/testdata` in the Go standard library.
- Pinned commit: `7b2881024c95a11ddb86663a616340aa3a88b67f` (Go 1.27.4).
- License: 3-Clause BSD, see `LICENSE`.

## Decoding

Go stores some fixtures in an encoded form to keep the source tree small.
Each is decoded here to a plain `.tar` so the reader sees the same bytes Go
reads:

- `*.tar.base64` — base64-encoded; decoded with standard base64.
- `*.tar.bz2` — bzip2-compressed; decompressed with bzip2.

The decoded names drop the encoding suffix (for example
`gnu-sparse-big.tar.base64` becomes `gnu-sparse-big.tar`).

## Excluded fixtures

These are deliberately not vendored:

- `gnu-sparse-many-zeros.tar` — decompresses to a 40 MB archive whose only
  purpose is to trip Go's sparse-map length limit (`errSparseTooLong`).
  That limit is exercised by a hand-built archive in `bad-archives.json`.
- `pax-bad-hdr-large.tar` — a 1 MB oversized pax header that trips
  `errPaxHeaderTooLarge`; likewise covered by `bad-archives.json`.
- `writer*.tar`, `small*.txt` — content for Go's writer tests, not reader
  fixtures.

## Expected results

`expected.json` lists, for each archive, the entries Go's reader reports (or
the error it reports), with the covering Go test name beside each in the
`go_test` field. It is the ground truth the reader must match for these
archives.

It is generated, not hand-written: `scripts/gen-go-expected.go` runs Go's own
`archive/tar` reader over every archive here and writes the file. That
generator needs a Go toolchain and is not part of the build; re-run it only to
refresh `expected.json` from a new pinned Go commit.
