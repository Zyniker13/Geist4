# 0003: M2 Reader — block-walking `Next()` mirror

## Context

M2 replaces the `TarReader.read` stub with a real reader that reads ustar, v7,
and GNU archives (with GNU long-name `L` and long-link `K` records), then pax
extended (`x`) and global (`g`) headers with every standard keyword, hard
links, content padding, and the end of the archive.

The reader must produce entries whose fields match Go's `archive/tar`
`Reader.Next()` (the oracle in `Tests/Conformance/go/expected.json`) and whose
content matches the archive bytes.

## Decision

The reader is a stateful block-walker that mirrors Go's `reader.go` `Next()`
dispatch, `readHeader`, `handleRegularFile`, `readSpecialFile`, `mergePAX`, and
the format-narrowing logic (`mayOnlyBe`, PAX/GNU evidence, collapse).

- **State.** `TarReader` holds the archive bytes, a byte offset, the current
  raw format (starting `ustar | pax | gnu`, mirroring Go's `Next()` start), and
  two evidence flags (`seenPax`, `seenGnu`). `read(_:)` walks to the end and
  returns all entries.
- **End of archive.** Two consecutive all-zero blocks end the archive. A
  missing or single zero block at the end of input is accepted (Go and GNU tar
  behaviour). A zero block followed by non-zero data is an error.
- **Format narrowing.** For each regular file or directory, the raw format is
  narrowed to the entry's own format (`mayOnlyBe`). PAX records set the PAX
  evidence; a GNU long-name/long-link record sets the GNU evidence. The
  committed format collapses `ustar|pax` to `pax` when PAX evidence was seen,
  and `ustar|pax|gnu` to `gnu` when GNU evidence was seen.
- **PAX records.** An `x` header's body is parsed into records and merged into
  the next entry's header (only when that header is ustar or pax). A `g`
  header's records are kept in a global map and merged into every entry. The
  standard keywords are `path`, `linkpath`, `size`, `uid`, `gid`, `uname`,
  `gname`, `mtime`, `atime`, `ctime` (with fractions), `charset`, `comment`,
  and `SCHILY.xattr.*`. `path` and `linkpath` may be split across records.
- **GNU long names.** An `L` record's body is the long name for the next
  entry; a `K` record's body is the long link name. They apply only to a GNU
  header.
- **Content.** Regular files (`0`, `\0`, `7`) have their content read and
  padded to a 512-byte block boundary. Header-only types (`1`, `2`, `3`, `4`,
  `5`, `6`) have no content. Sparse files (`S`) are not read in M2 (M3).
- **`TarEntry`** is widened to carry every header field the oracle records
  (name, linkName, mode, uid, gid, modTimeSec, modTimeNan, typeFlag, size,
  devMajor, devMinor, format, paxRecords) plus `content`.
- **String fields are UTF-8 lossy.** Go's `parseString` and `parsePAXRecord`
  are byte-preserving substrings; the oracle decodes them as UTF-8 with U+FFFD
  replacement. The reader decodes every string field (name, linkName, userName,
  groupName, PAX keys and values) with `String(decoding:as: UTF8.self)`, which
  is lossy in the same way, so a non-UTF-8 name like `hi\x80\x81\x82\x83bye`
  becomes `hi` + four U+FFFD + `bye`, matching the oracle.
- **GNU prefix fallback.** For a GNU header, the atime (`345..<357`) and ctime
  (`357..<369`) fields are parsed as numbers only when their first byte is
  non-zero. If either fails, the reader adopts the pre-Go1.8 behaviour: it
  treats the atime/ctime region as the USTAR prefix field, adopts it only when
  it is pure ASCII with no NUL byte, and forces the format to `<unknown>`
  (mirroring golang.org/issues/12594 and /21005). This is what makes
  `invalid-go17.tar` report `<97×a>/foo` with format `<unknown>`.
- **Prefix join is unconditional.** The `prefix` field is joined onto the name
  as `prefix + "/" + name` whenever it is non-empty, for every format, mirroring
  Go's `reader.go` join. The prefix is set for USTAR, PAX, and STAR blocks, and
  for GNU blocks only in the fallback above.
- **Sparse files are rejected in M2.** A sparse header (`S`, or a pax header
  with `GNU.sparse.*` records) throws `malformed("sparse files are not
  supported yet")` rather than being read. Go's `Next()` returns the sparse
  `Header` and errors only when its content is read; the reader is stricter,
  which is safe by default. Sparse reading is M3.
- **Bad archives.** `Tests/Fixtures/bad-archives.json` records the specific
  `malformed` message each of the 8 invalid-header archives must throw. The
  reader reports the specific field that failed (e.g. `invalid PAX mtime`),
  which is more precise than Go's generic `archive/tar: invalid tar header`
  but is an error in every case, never a crash or hang.
- **`g`-entry mtime.** Go reports `mod_time_sec: -62135596800` for a `g`
  (global) entry: that is the zero `time.Time`, an artifact of Go's PAX merge,
  not a data value. The conformance test therefore compares `g` entries on
  name, typeflag, format, and pax_records only, not on mtime.
- **Global PAX records are not merged into entries.** A `g` header's records
  are reported on the `g` entry itself; they are not merged into every
  following entry, matching the oracle (which records them only on the `g`
  entry).

## Consequences

- The reader is a single pass over the bytes; it never holds more than one
  entry's content at a time.
- `expected-failures.txt` shrinks to the sparse archives only, because every
  non-sparse fixture and Go archive now reads to its expected entries.
- The conformance test compares each entry's fields (name, linkname, mode,
  uid, gid, mod_time_sec, mod_time_nan, typeflag, size, devmajor, devminor,
  format, pax_records) against `expected.json`, and each regular file's
  content against the archive bytes.
