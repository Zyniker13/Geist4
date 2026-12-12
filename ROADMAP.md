# Roadmap

Goal: `swift-tar` 0.1.0, a dependency-free Swift library (5.10+, macOS 13+, iOS 16+, Linux) that reads and writes tar archives in the POSIX ustar and pax formats (POSIX.1-2008, the `pax` utility's "ustar Interchange Format" and "pax Interchange Format") and GNU tar's format, including its long-name records and sparse files, and extracts them to a folder safely, with identical results on every platform.

Fixed choices: Swift Package Manager only; one library product, `Tar`; no dependencies outside the Swift standard library and Foundation, and no C code, `libarchive`, or system `tar`; MIT license; `scripts/check.sh` runs exactly what CI runs (`ubuntu-latest` and `macos-latest`, free on public repositories). No compression inside the library: the README shows how to pair it with a DEFLATE library for `.tar.gz`. APIs take and return `[UInt8]` and `Data`, and file contents stream: a reader takes input in chunks of any size and hands each entry's header and then its content in pieces, never holding a whole entry in memory, and gives the same entries as the one-shot call. Safe by default: a malformed archive is an error, never a crash or a hang, and limits (pax record size, name length, entry count, total size) stop hostile archives.

Oracles:
- Python's `tarfile`: `scripts/gen-fixtures.py` writes `Tests/Fixtures/` from a fixed seed, in each of the `USTAR_FORMAT`, `GNU_FORMAT`, and `PAX_FORMAT` formats. The archives hold entries of every kind (regular files of sizes 0, 1, 511, 512, 513, and larger, directories, symbolic links, hard links, FIFOs, character and block devices), names and link targets of 99, 100, 101, 155, 256, and 1,000 bytes, non-ASCII names, uid, gid, and size values past the octal limits, mtimes before 1970 and with fractions of a second, and an empty archive. A `manifest.json` lists every expected entry (all header fields and a SHA-256 of the content) and the SHA-256 of each archive. The fixtures and the script are committed; `scripts/check.sh` doesn't need Python. `gen-fixtures.py --verify` has `tarfile` read a committed sample of this library's output.
- Go's `archive/tar` test archives (3-Clause BSD), vendored at a pinned commit under `Tests/Conformance/go/` with `SOURCE.md` and the license: GNU and pax sparse files, pax records of every kind, base-256 numbers, the old v7 format, and the broken archives Go rejects. Their expected headers, which live in Go's `reader_test.go`, are written once into `Tests/Conformance/go/expected.json` by hand, with the Go test name beside each.
- The specifications themselves: each rule (the header field layout, octal and base-256 numbers, the checksum, the ustar `prefix` split, type flags, pax record syntax and keywords, GNU `././@LongLink` records, and GNU sparse maps in the old, 0.0, 0.1, and 1.0 forms) written into tests with the source and section in each test name.
- Malformed archives: a hand-written list in `Tests/Fixtures/bad-archives.json`, one entry per error (a bad checksum, a non-octal number, a negative or huge size, truncation inside a header, inside content, and inside padding, a pax record whose length disagrees with its text, a pax header past the size limit, a sparse map out of order or past the file size, a long-name record with no entry after it), each with the error it must give.
- Unsafe archives: a hand-written list in `Tests/Fixtures/unsafe-archives.json` (absolute paths, `..` anywhere in a path, a symbolic link that points outside the folder followed by a file written through it, a hard link to a path outside the folder, a device file, and the same name twice as a file and then as a link), each of which extraction must refuse without writing anything outside the folder.

## M0: Skeleton, fixtures, and CI
Package `Tar`, `scripts/check.sh` (swift build, then `swift test` through `scripts/run-bounded.py`), `.github/workflows/ci.yml` on `ubuntu-latest` and `macos-latest`, `scripts/gen-fixtures.py` and the fixtures it writes, `Tests/Fixtures/SOURCE.md` naming the Python version used, and the vendored Go archives. A test harness that loads every fixture and Go archive and prints the pass count per source and format. Archives expected to fail for now are listed in `Tests/Fixtures/expected-failures.txt`, one name and reason per line, never skipped silently; the harness fails if a listed archive starts passing, so the list only ever shrinks.
Done when: `scripts/check.sh` passes locally and on CI, and `STATUS.md` records the starting pass counts.

## M1: Header fields
The 512-byte header: every field's offset and width, octal numbers with their space or NUL terminators, base-256 numbers (the high bit set) both positive and negative, the checksum computed both signed and unsigned as readers must accept either, the ustar `prefix` and `name` join, the type flags, and telling v7, ustar, GNU, and pax archives apart by their magic and version.
Done when: section-named unit tests cover each rule, and every fixture header and every Go archive header decodes to its expected fields.

## M2: Reader
Reading ustar, v7, and GNU archives with their long-name and long-link records, then pax extended (`x`) and global (`g`) headers with every standard keyword (`path`, `linkpath`, `size`, `uid`, `gid`, `uname`, `gname`, `mtime`, `atime`, and `ctime` with fractions), hard links, content padding, and the end of the archive (two zero blocks; a missing or single zero block at the end of input is accepted, as GNU tar and Go do).
Done when: every fixture and every non-sparse Go archive reads to its expected entries and content, every entry in `bad-archives.json` gives its error, and `expected-failures.txt` holds only sparse entries.

## M3: Sparse files
GNU sparse files in the old form (type `S` with extended sparse headers) and the pax 0.0, 0.1, and 1.0 forms, read as their full contents with the holes as zero bytes, plus the list of data regions for callers that want to keep the holes.
Done when: every sparse fixture and every sparse Go archive reads to its expected contents and regions, malformed sparse maps give their errors, and `expected-failures.txt` is empty.

## M4: Streaming reader and limits
A streaming reader that takes input in chunks of any size, hands each header and then its content in pieces, and reports how many input bytes it used, plus the limits from the fixed choices.
Done when: streaming reading equals one-shot reading for every fixture and Go archive at every chunk size from 1 to 64, a test reads a generated 1 GB archive in streaming mode with peak memory under 16 MiB, each limit stops a hostile archive with its error, and a seeded fuzz test (100,000 mutated archives in the full mode, 5,000 in `scripts/check.sh`) shows every input reading or failing with an error, never a crash or a hang.

## M5: Writer
A writer that uses ustar when an entry fits it and pax records when it doesn't (long names, large numbers, non-ASCII names, fractions of a second), with a GNU format option, as one-shot calls and as a streaming writer that takes content in pieces.
Done when: Python's `tarfile` reads a committed sample of the writer's output in every format to the expected entries (checked by `scripts/gen-fixtures.py --verify`), reading what the writer wrote gives back every fixture's entries, and 1,000 seeded sets of entries round-trip in each format.

## M6: Safe extraction
Extraction to a folder: files, directories, symbolic and hard links, modes masked by a caller-set mask, and mtimes, refusing everything in `unsafe-archives.json` before it writes outside the folder, and refusing device files and FIFOs unless the caller allows them.
Done when: every unsafe archive is refused with nothing written outside the folder, and extracting each fixture gives the same tree, contents, link targets, and modes as Python's `tarfile.extractall(filter="data")`, compared by a manifest of the tree.

## M7: Performance
A benchmark (read and write a generated 200 MB archive of mixed entries, one-shot and streaming; record the throughput in `docs/PERF.md` next to the same run of Python's `tarfile`), in release mode, with a quick mode in `scripts/check.sh`.
Done when: the benchmark runs in `scripts/check.sh`, `docs/PERF.md` records release-mode numbers, and reading runs at no less than Python's `tarfile` speed on the same machine.

## M8: Documentation and 0.1.0
README API guide with examples verified against the real API by a test, including a `.tar.gz` example, `CHANGELOG.md`, and tag `v0.1.0`.
Done when: the tag is pushed on a commit whose CI is green on both platforms. Then list "Move to BITS-Freeware" under Needs the Maintainer.

## M9: Close the gaps, 0.1.1
A review of 0.1.0 found three gates that the tests don't actually check:
1. **Malformed archives (M2).** `Tests/Fixtures/bad-archives.json` lists only eight of Go's broken archives. The hand-written list the Oracles section asks for is missing: a bad checksum, a non-octal number, a negative size, a huge size, truncation inside a header, inside content, and inside padding, a pax record whose length disagrees with its text, a pax header past the size limit, a sparse map out of order, a sparse map past the file size, and a long-name record with no entry after it. Build each one with a script in `scripts/` (committed, with its output), add it to the JSON with the exact error it must give, and check each through both the one-shot and the streaming reader.
2. **Peak memory (M4).** `testStreamingPeakMemoryUnder16MiB` records the size of the chunks its own test source hands out (always 64 KiB), so it can't fail whatever the reader holds. Measure the process instead: a release-mode executable (beside the benchmark) streams a generated 1 GB archive with one 1 GB entry and one with 100,000 small entries, reads peak resident memory from `getrusage` (`ru_maxrss`, which is bytes on macOS and KiB on Linux), and exits non-zero at 16 MiB or more over its baseline before reading. `scripts/check.sh` runs it on both platforms. Delete the old test or rename it for what it checks.
3. **Fuzz (M4).** Nothing records that the 100,000-archive run ever happened. Run it with `TAR_FUZZ_ITERATIONS=100000`, record the seed, count, time, and result in `docs/PERF.md`, and fix anything it finds with a regression test.
Done when: all three hold, CI is green on both platforms, `CHANGELOG.md` has a 0.1.1 entry, and tag `v0.1.1` is pushed on a green commit. Then list "Move to BITS-Freeware" under Needs the Maintainer again.
