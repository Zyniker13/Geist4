import Foundation

// M7 benchmark: read and write a generated 200 MB archive of mixed entries,
// one-shot and streaming, in release mode. Prints throughput in MB/s.
//
// Compiled by scripts/check.sh together with the Tar sources (top-level
// statements need a main.swift), staged as main.swift:
//   cp scripts/gen-perf-sample.swift "$TMPDIR/main.swift"
//   swiftc -O Sources/Tar/*.swift "$TMPDIR/main.swift" -o "$TMPDIR/gen-perf-sample"
//
// Usage: gen-perf-sample [output-dir]
//   Builds the 200 MB mixed archive, then benchmarks:
//     write one-shot (TarWriter.encode)
//     write streaming (TarStreamWriter)
//     read one-shot (TarReader.read)
//     read streaming (TarStreamReader + readContentPiece)
//
// The archive is written to the output dir (default: scratch) so the 200 MB
// never lands in the working copy.

let scratch = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1])
    : URL(fileURLWithPath: ProcessInfo.processInfo.environment["PERF_SCRATCH"]
        ?? "/Volumes/BITS-m02-e01/hermes/geist4/scratch")

/// A TarSource that reads the archive from disk in fixed-size chunks, so the
/// streaming benchmark measures real read(I/O) + decode, not a memory copy.
struct DiskSource: TarSource {
    let handle: FileHandle
    let chunkSize: Int
    init(path: String, chunkSize: Int) throws {
        self.handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        self.chunkSize = chunkSize
    }
    mutating func read() throws -> [UInt8]? {
        let data = handle.readData(ofLength: chunkSize)
        if data.isEmpty { return nil }
        return [UInt8](data)
    }
}

// The mixed entry set: a spread of sizes and types, repeated to reach ~200 MB.
// File sizes: 0, 1, 511, 512, 513, 4096, 65536 bytes. Plus a directory, a
// symlink, and a hardlink. The content is deterministic (seeded), so the
// reader and writer see the same bytes.
func mixedEntries(targetBytes: Int) -> [TarEntry] {
    var entries: [TarEntry] = []
    var total = 0
    let sizes = [0, 1, 511, 512, 513, 4096, 65536]
    var index = 0
    var seed: UInt64 = 0x24F963142F6AE1B3
    func nextByte() -> UInt8 {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return UInt8(truncatingIfNeeded: seed >> 33)
    }
    while total < targetBytes {
        let size = sizes[index % sizes.count]
        var content = [UInt8]()
        content.reserveCapacity(size)
        for _ in 0..<size { content.append(nextByte()) }
        total += size
        entries.append(TarEntry(
            name: "file-\(index)-\(size)",
            mode: 0o644, uid: 1000, gid: 1000, modTimeSec: 1700000000,
            typeFlag: 0x30, size: Int64(size),
            content: TarContent(inline: content)
        ))
        index += 1
        if index % 7 == 0 {
            entries.append(TarEntry(
                name: "dir-\(index)", mode: 0o755, uid: 1000, gid: 1000,
                modTimeSec: 1700000000, typeFlag: 0x35
            ))
        }
        if index % 11 == 0 {
            entries.append(TarEntry(
                name: "link-\(index)", linkName: "file-\(index - 1)-\(sizes[(index - 1) % sizes.count])",
                mode: 0o777, uid: 1000, gid: 1000, modTimeSec: 1700000000,
                typeFlag: 0x32
            ))
        }
    }
    return entries
}

func mb(_ bytes: Int) -> Double { Double(bytes) / 1_000_000.0 }

func timeIt(_ label: String, _ body: () throws -> Int) rethrows -> Double {
    let start = Date()
    let bytes = try body()
    let elapsed = Date().timeIntervalSince(start)
    let rate = mb(bytes) / elapsed
    print(String(format: "%@: %.1f MB in %.3f s = %.1f MB/s", label, mb(bytes), elapsed, rate))
    return rate
}

// Build the archive. The target size comes from PERF_TARGET_BYTES (default
// 200 MB) so scripts/check.sh can run a quick 20 MB mode.
let targetBytes = Int(ProcessInfo.processInfo.environment["PERF_TARGET_BYTES"] ?? "200000000") ?? 200_000_000
let entries = mixedEntries(targetBytes: targetBytes)
let archive = try TarWriter(format: .gnu).encode(TarArchive(entries: entries))
let archivePath = scratch.appendingPathComponent("perf-\(targetBytes / 1_000_000)mb.tar")
// Write to disk so the streaming reader reads from a real source.
try Data(archive).write(to: archivePath)
print("wrote \(archivePath.path) (\(mb(archive.count)) MB, \(entries.count) entries)")

// Write benchmarks.
_ = try timeIt("write one-shot") {
    let bytes = try TarWriter(format: .gnu).encode(TarArchive(entries: entries))
    return bytes.count
}
_ = try timeIt("write streaming") {
    var w = TarStreamWriter(format: .gnu)
    for e in entries { try w.writeEntry(e) }
    let bytes = try w.finish()
    return bytes.count
}

// Read benchmarks (from the in-memory archive).
_ = try timeIt("read one-shot") {
    let read = try TarReader().read(archive)
    var n = 0
    for e in read { n += Int(e.content.size) }
    return n
}
_ = try timeIt("read streaming") {
    var r = TarStreamReader(source: ChunkedSource(archive, chunkSize: 65536))
    var n = 0
    while let e = try r.next() {
        n += Int(e.size)
        while try r.readContentPiece(maxSize: 65536) != nil {}
    }
    return n
}

// Read from disk (streaming), to measure real I/O + decode.
_ = try timeIt("read streaming from disk") {
    var r = TarStreamReader(source: try DiskSource(path: archivePath.path, chunkSize: 65536))
    var n = 0
    while let e = try r.next() {
        n += Int(e.size)
        while try r.readContentPiece(maxSize: 65536) != nil {}
    }
    return n
}

// Clean up the scratch archive when it is a transient quick-mode file.
if ProcessInfo.processInfo.environment["PERF_CLEANUP"] == "1" {
    try? FileManager.default.removeItem(at: archivePath)
}
