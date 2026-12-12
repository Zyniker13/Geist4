# Changelog

All notable changes to swift-tar are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-12-12

First release. A dependency-free Swift library for reading and writing tar
archives in the POSIX ustar and pax formats and GNU tar's, including its long
names and sparse files, one-shot and streaming, with limits against hostile
archives and an extractor that never writes outside its folder.

### Added

- **Reader** (`TarReader`): reads ustar, v7, pax, and GNU archives, including
  GNU long-name (`L`) and long-link (`K`) records, PAX extended (`x`) and
  global (`g`) headers with every standard keyword, hard links, content
  padding, and the end of the archive. Mirrors Go's `archive/tar` dispatch.
- **Streaming reader** (`TarStreamReader`): reads from any `TarSource` in
  chunks of any size and yields one entry at a time, holding at most one block
  plus the current content piece. Enforces `TarLimits` (entry count, total
  size, name length, PAX record size) so a hostile archive is an error, never
  a crash or a hang.
- **Writer** (`TarWriter`): writes ustar, pax, and GNU archives, picking the
  representation that fits each entry (PAX records for long names and large
  numbers, GNU `L`/`K` long-name records, base-256 for negative values).
- **Streaming writer** (`TarStreamWriter`): writes entry content in pieces.
- **Safe extractor** (`TarExtractor`): extracts into a folder, refusing
  anything that would write outside it before it writes anything. Mirrors
  Python's `tarfile` data filter: refuses `..` escapes, absolute paths,
  absolute and outside link targets, and device files and FIFOs unless the
  caller allows them. Masks modes by a caller-set mask, preserves mtimes,
  never sets ownership.
- **Sparse files**: reads GNU and PAX sparse files (old-GNU sparse, PAX
  `GNU.sparse.*` 0.0, 0.1, and 1.0).
- **Conformance**: held to Python's `tarfile` and Go's `archive/tar` test
  archives, with a generated fixture set and a Go oracle.
- **Documentation**: README API guide with examples verified against the real
  API by a test, including a `.tar.gz` example; `docs/PERF.md` with
  release-mode benchmarks.

### Notes

- No compression inside the library, by design: pair it with a DEFLATE
  library for `.tar.gz`.
- Works on macOS, iOS, and Linux.
