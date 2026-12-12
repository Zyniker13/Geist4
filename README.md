# swift-tar

Tar archives for Swift with no dependencies: read and write POSIX ustar, pax,
and GNU tar, including long names, large files, and sparse files, one-shot or
streaming, with an extractor that refuses archives that try to write outside
their folder. Works on macOS, iOS, and Linux.

Status: early development. See `ROADMAP.md` and `STATUS.md`. License: MIT.

## Installation

Add the package to your `Package.swift`:

```swift
.dependencies([
    .package(url: "https://github.com/Zyniker13/Geist4", from: "0.1.0"),
])
```

and add `"Tar"` to your target's dependencies.

## Reading

```swift
import Tar

let data = try Data(contentsOf: URL(fileURLWithPath: "archive.tar"))
let entries = try TarReader().read([UInt8](data))
for entry in entries {
    print(entry.name, entry.size, entry.typeFlag)
    if let content = entry.content.inline {
        print("  content:", content.count, "bytes")
    }
}
```

`TarEntry` carries `name`, `linkName`, `mode`, `uid`, `gid`, `modTimeSec`,
`modTimeNan`, `typeFlag`, `size`, `devMajor`, `devMinor`, `format`,
`paxRecords`, and `content`. A malformed archive throws `TarError.malformed`;
it never crashes or hangs.

### Streaming reads

For archives too large to hold in memory, `TarStreamReader` yields one entry
at a time and streams content in pieces:

```swift
var reader = TarStreamReader(source: ChunkedSource(bytes, chunkSize: 65536))
while let entry = try reader.next() {
    while let piece = try reader.readContentPiece(maxSize: 65536) {
        // process piece without holding the whole entry
    }
}
```

`TarSource` is a protocol: any source that hands out chunks of any size works.
Limits (`TarLimits`) cap entry count, total size, name length, and PAX record
size, so a hostile archive is an error, never a hang.

## Writing

```swift
import Tar

var entries = [TarEntry]()
entries.append(TarEntry(
    name: "hello.txt",
    mode: 0o644, uid: 1000, gid: 1000, modTimeSec: 1700000000,
    typeFlag: 0x30, size: 12,
    content: TarContent(inline: Array("hello, world!".utf8))
))
entries.append(TarEntry(
    name: "link", linkName: "hello.txt",
    mode: 0o777, uid: 1000, gid: 1000, modTimeSec: 1700000000,
    typeFlag: 0x32
))
let bytes = try TarWriter(format: .gnu).encode(TarArchive(entries: entries))
try Data(bytes).write(to: URL(fileURLWithPath: "out.tar"))
```

Formats: `.ustar`, `.pax`, `.gnu`, `.v7`. The writer picks the representation
that fits each entry (PAX records for long names and large numbers, GNU
`L`/`K` long-name records, base-256 for negative values).

### Streaming writes

`TarStreamWriter` writes entry content in pieces:

```swift
var writer = TarStreamWriter(format: .gnu)
try writer.beginEntry(entry)
try writer.writeContentPiece(firstChunk)
try writer.writeContentPiece(secondChunk)
try writer.endEntry()
let bytes = try writer.finish()
```

## Safe extraction

`TarExtractor` extracts an archive into a folder, refusing anything that would
write outside it, before it writes anything:

```swift
let entries = try TarReader().read([UInt8](data))
try TarExtractor().extract(entries, to: destinationURL)
```

Refusals (mirroring Python's `tarfile` data filter):

- `TarExtractionError.outsideDestination` — a `..` escape, or a name that
  resolves to the destination itself.
- `TarExtractionError.absolutePath` — a name that stays absolute after
  stripping the leading `/`.
- `TarExtractionError.absoluteLink` — an absolute symlink or hard-link target.
- `TarExtractionError.linkOutside` — a link target that resolves outside the
  destination.
- `TarExtractionError.specialFile` — a device file or FIFO, unless the caller
  sets `TarExtractOptions(allowSpecials: true)`.

Modes are masked by a caller-set mask (default `0o755`); directories and
symlinks get a fixed `0o755`; mtimes are preserved; ownership is never set.

## `.tar.gz`

The library has no compression by design (see `ROADMAP.md`). Pair it with a
DEFLATE library for `.tar.gz`. On Apple platforms, the system `Compression`
framework works. This is a complete, tested round-trip (it runs in
`Tests/TarTests/ReadmeExamplesTests.swift`):

```swift
import Compression

/// DEFLATE-compress bytes with the system Compression framework.
func deflate(_ data: [UInt8]) throws -> [UInt8] {
    // A generous bound: zlib adds a small header and a few bytes.
    let bound = data.count + 64
    var out = [UInt8](repeating: 0, count: bound)
    let n = out.withUnsafeMutableBufferPointer { dst -> Int in
        data.withUnsafeBufferPointer { src -> Int in
            compression_encode_buffer(
                dst.baseAddress!, dst.count, src.baseAddress!, src.count,
                nil, COMPRESSION_ZLIB)
        }
    }
    out.removeLast(out.count - n)
    return out
}

/// DECOMPRESS bytes with the system Compression framework.
func inflate(_ data: [UInt8], expectedSize: Int) throws -> [UInt8] {
    var out = [UInt8](repeating: 0, count: expectedSize)
    let n = out.withUnsafeMutableBufferPointer { dst -> Int in
        data.withUnsafeBufferPointer { src -> Int in
            compression_decode_buffer(
                dst.baseAddress!, dst.count, src.baseAddress!, src.count,
                nil, COMPRESSION_ZLIB)
        }
    }
    out.removeLast(out.count - n)
    return out
}

// Write a tar, compress it, decompress, and read it back.
let tarBytes = try TarWriter(format: .gnu).encode(TarArchive(entries: entries))
let compressed = try deflate(tarBytes)
// ... write `compressed` to "archive.tar.gz" ...
let roundTrip = try inflate(compressed, expectedSize: tarBytes.count)
let read = try TarReader().read(roundTrip)
```

On Linux, pair swift-tar with a DEFLATE library of your choice (for example
`libdeflate` or `zlib`); the tar layer is identical.

## Performance

See `docs/PERF.md` for release-mode benchmarks: reading runs at roughly 5–6x
Python's `tarfile` and writing at roughly 9x on the same machine.
