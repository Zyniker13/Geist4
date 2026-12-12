import Foundation
#if canImport(Compression)
import Compression
#endif
import Tar
import XCTest

/// Verifies the README examples against the real API, so the documented code
/// cannot drift from what the library actually does.
final class ReadmeExamplesTests: XCTestCase {
    // MARK: - Reading

    func testReadmeReadExample() throws {
        // Build an archive, then read it back exactly as the README shows.
        let entry = TarEntry(
            name: "hello.txt", mode: 0o644, uid: 1000, gid: 1000,
            modTimeSec: 1700000000, typeFlag: 0x30, size: 13,
            content: TarContent(inline: Array("hello, world!".utf8))
        )
        let bytes = try TarWriter(format: .gnu).encode(TarArchive(entries: [entry]))
        let entries = try TarReader().read(bytes)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].name, "hello.txt")
        XCTAssertEqual(entries[0].size, 13)
        XCTAssertEqual(entries[0].typeFlag, 0x30)
        let content = try XCTUnwrap(entries[0].content.inline)
        XCTAssertEqual(content.count, 13)
        XCTAssertEqual(String(decoding: content, as: UTF8.self), "hello, world!")
    }

    // MARK: - Streaming reads

    func testReadmeStreamReadExample() throws {
        let entry = TarEntry(
            name: "big.bin", mode: 0o644, uid: 1000, gid: 1000,
            modTimeSec: 1700000000, typeFlag: 0x30, size: 100_000,
            content: TarContent(inline: [UInt8](repeating: 7, count: 100_000))
        )
        let bytes = try TarWriter(format: .gnu).encode(TarArchive(entries: [entry]))
        var reader = TarStreamReader(source: ChunkedSource(bytes, chunkSize: 65536))
        var total = 0
        while let e = try reader.next() {
            XCTAssertEqual(e.name, "big.bin")
            while let piece = try reader.readContentPiece(maxSize: 65536) {
                total += piece.count
            }
        }
        XCTAssertEqual(total, 100_000)
    }

    // MARK: - Writing

    func testReadmeWriteExample() throws {
        var entries = [TarEntry]()
        entries.append(TarEntry(
            name: "hello.txt", mode: 0o644, uid: 1000, gid: 1000,
            modTimeSec: 1700000000, typeFlag: 0x30, size: 13,
            content: TarContent(inline: Array("hello, world!".utf8))
        ))
        entries.append(TarEntry(
            name: "link", linkName: "hello.txt", mode: 0o777, uid: 1000,
            gid: 1000, modTimeSec: 1700000000, typeFlag: 0x32
        ))
        let bytes = try TarWriter(format: .gnu).encode(TarArchive(entries: entries))
        // Read back with the one-shot reader and with Python-comparable fields.
        let read = try TarReader().read(bytes)
        XCTAssertEqual(read.count, 2)
        XCTAssertEqual(read[0].name, "hello.txt")
        XCTAssertEqual(read[1].name, "link")
        XCTAssertEqual(read[1].linkName, "hello.txt")
        XCTAssertEqual(read[1].typeFlag, 0x32)
    }

    // MARK: - Streaming writes

    func testReadmeStreamWriteExample() throws {
        let entry = TarEntry(
            name: "pieces.bin", mode: 0o644, uid: 1000, gid: 1000,
            modTimeSec: 1700000000, typeFlag: 0x30, size: 10,
            content: TarContent(inline: [UInt8](repeating: 3, count: 10))
        )
        var writer = TarStreamWriter(format: .gnu)
        try writer.beginEntry(entry)
        try writer.writeContentPiece([UInt8](repeating: 3, count: 4))
        try writer.writeContentPiece([UInt8](repeating: 3, count: 6))
        try writer.endEntry()
        let bytes = try writer.finish()
        let read = try TarReader().read(bytes)
        XCTAssertEqual(read.count, 1)
        XCTAssertEqual(read[0].content.inline, [UInt8](repeating: 3, count: 10))
    }

    // MARK: - Safe extraction

    func testReadmeExtractExample() throws {
        let entry = TarEntry(
            name: "safe.txt", mode: 0o644, uid: 1000, gid: 1000,
            modTimeSec: 1700000000, typeFlag: 0x30, size: 5,
            content: TarContent(inline: Array("safe!".utf8))
        )
        let bytes = try TarWriter(format: .gnu).encode(TarArchive(entries: [entry]))
        let entries = try TarReader().read(bytes)
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-tar-readme-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dest) }
        try TarExtractor().extract(entries, to: dest)
        let out = dest.appendingPathComponent("safe.txt")
        let data = try Data(contentsOf: out)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "safe!")
    }

    func testReadmeExtractRefusesEscape() throws {
        let entry = TarEntry(
            name: "../escape.txt", mode: 0o644, uid: 1000, gid: 1000,
            modTimeSec: 1700000000, typeFlag: 0x30, size: 5,
            content: TarContent(inline: Array("safe!".utf8))
        )
        let bytes = try TarWriter(format: .gnu).encode(TarArchive(entries: [entry]))
        let entries = try TarReader().read(bytes)
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("swift-tar-readme-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dest) }
        XCTAssertThrowsError(try TarExtractor().extract(entries, to: dest)) { error in
            guard case TarExtractionError.outsideDestination = error else {
                XCTFail("expected outsideDestination, got \(error)")
                return
            }
        }
    }

    // MARK: - .tar.gz (macOS only: the Compression framework)

    #if canImport(Compression)
    /// DEFLATE-compress bytes with the system Compression framework, exactly
    /// as the README shows.
    private func deflate(_ data: [UInt8]) throws -> [UInt8] {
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
    private func inflate(_ data: [UInt8], expectedSize: Int) throws -> [UInt8] {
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

    func testReadmeTarGzRoundTrip() throws {
        let entry = TarEntry(
            name: "gz.txt", mode: 0o644, uid: 1000, gid: 1000,
            modTimeSec: 1700000000, typeFlag: 0x30, size: 13,
            content: TarContent(inline: Array("hello, world!".utf8))
        )
        let tarBytes = try TarWriter(format: .gnu).encode(TarArchive(entries: [entry]))
        let compressed = try deflate(tarBytes)
        XCTAssertLessThan(compressed.count, tarBytes.count,
                          "deflate should shrink this archive")
        let roundTrip = try inflate(compressed, expectedSize: tarBytes.count)
        XCTAssertEqual(roundTrip, tarBytes)
        // And the round-tripped bytes read back to the original entry.
        let read = try TarReader().read(roundTrip)
        XCTAssertEqual(read.count, 1)
        XCTAssertEqual(read[0].name, "gz.txt")
        XCTAssertEqual(String(decoding: read[0].content.inline ?? [], as: UTF8.self),
                       "hello, world!")
    }
    #endif
}
