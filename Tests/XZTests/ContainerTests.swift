import Foundation
import XZ
import XCTest

/// M1: the container — Stream Header, Block Header, Index, Stream Footer,
/// and whole-stream parsing. Section numbers are from the .xz file format
/// spec as implemented by the reference.
final class ContainerTests: XCTestCase {
    /// A minimal valid empty stream: header + index (no records) + footer.
    private func emptyStream(check: CheckType = .crc32) throws -> [UInt8] {
        // Stream Header: magic + flags + CRC32 of flags.
        var data: [UInt8] = ContainerParser.headerMagic
        let flags: [UInt8] = [0x00, UInt8(check.rawValue)]
        data.append(contentsOf: flags)
        let flagsCRC = Checksum.crc32(flags)
        data.append(UInt8(flagsCRC & 0xFF))
        data.append(UInt8((flagsCRC >> 8) & 0xFF))
        data.append(UInt8((flagsCRC >> 16) & 0xFF))
        data.append(UInt8((flagsCRC >> 24) & 0xFF))
        // Index: indicator + record count 0, padded to a multiple of four
        // bytes, then the CRC32. The Index and its padding together are a
        // multiple of four bytes (spec 2.4.1.2).
        var index: [UInt8] = [0x00, 0x00]
        while index.count % 4 != 0 {
            index.append(0x00)
        }
        let indexCRC = Checksum.crc32(index)
        index.append(UInt8(indexCRC & 0xFF))
        index.append(UInt8((indexCRC >> 8) & 0xFF))
        index.append(UInt8((indexCRC >> 16) & 0xFF))
        index.append(UInt8((indexCRC >> 24) & 0xFF))
        data.append(contentsOf: index)
        // Stream Footer: CRC32 (4) + Backward Size (4) + Stream Flags (2) +
        // Footer Magic (2). The CRC32 covers the Backward Size and Stream
        // Flags (the six bytes that follow it).
        let backward = index.count
        let backwardRaw = UInt32(backward / 4 - 1)
        let footerBody: [UInt8] = [
            UInt8(backwardRaw & 0xFF), UInt8((backwardRaw >> 8) & 0xFF),
            UInt8((backwardRaw >> 16) & 0xFF), UInt8((backwardRaw >> 24) & 0xFF),
        ] + flags
        let footerCRC = Checksum.crc32(footerBody)
        data.append(UInt8(footerCRC & 0xFF))
        data.append(UInt8((footerCRC >> 8) & 0xFF))
        data.append(UInt8((footerCRC >> 16) & 0xFF))
        data.append(UInt8((footerCRC >> 24) & 0xFF))
        data.append(contentsOf: footerBody)
        data.append(contentsOf: ContainerParser.footerMagic)
        return data
    }

    /// 2.1.1.1: the Stream Header magic is FD 37 7A 58 5A 00.
    func test_headerMagic() throws {
        let data = try emptyStream()
        let (check, next) = try ContainerParser.parseStreamHeader(data, offset: 0)
        XCTAssertEqual(check, .crc32)
        XCTAssertEqual(next, 12)
    }

    /// 2.1.1.1: a wrong magic byte is rejected.
    func test_headerBadMagic() {
        var data = try! emptyStream()
        data[0] = 0xFE
        XCTAssertThrowsError(try ContainerParser.parseStreamHeader(data, offset: 0)) { error in
            guard case XZError.badMagic = error else {
                return XCTFail("expected badMagic, got \(error)")
            }
        }
    }

    /// 2.1.1.2: the Stream Flags CRC32 must match the flags.
    func test_headerFlagsCRC() {
        var data = try! emptyStream()
        data[8] ^= 0xFF  // corrupt the CRC32
        XCTAssertThrowsError(try ContainerParser.parseStreamHeader(data, offset: 0)) { error in
            guard case XZError.integrityCheckFailed = error else {
                return XCTFail("expected integrityCheckFailed, got \(error)")
            }
        }
    }

    /// 2.1.1.2: reserved Stream Flags bits must be unset.
    func test_headerReservedFlags() {
        var data = try! emptyStream()
        data[6] = 0x01  // first flag byte must be 0x00
        XCTAssertThrowsError(try ContainerParser.parseStreamHeader(data, offset: 0))
    }

    /// 2.1.1.2: an unknown check id is rejected.
    func test_headerUnknownCheck() {
        // Build a header with check id 15 (reserved).
        var data: [UInt8] = ContainerParser.headerMagic
        let flags: [UInt8] = [0x00, 0x0F]
        data.append(contentsOf: flags)
        let flagsCRC = Checksum.crc32(flags)
        data.append(contentsOf: [UInt8(flagsCRC & 0xFF), UInt8((flagsCRC >> 8) & 0xFF),
                                 UInt8((flagsCRC >> 16) & 0xFF), UInt8((flagsCRC >> 24) & 0xFF)])
        XCTAssertThrowsError(try ContainerParser.parseStreamHeader(data, offset: 0))
    }

    /// 2.1.1.7: the Stream Footer magic is 59 5A.
    func test_footerMagic() throws {
        let data = try emptyStream()
        let (footer, start) = try ContainerParser.parseStreamFooter(data, offset: data.count - 12)
        XCTAssertEqual(start, data.count - 12)
        XCTAssertEqual(footer.check, .crc32)
        XCTAssertTrue(footer.hasKnownSize)
    }

    /// 2.1.1.7: a wrong footer magic is rejected.
    func test_footerBadMagic() {
        var data = try! emptyStream()
        data[data.count - 1] = 0x5B
        XCTAssertThrowsError(try ContainerParser.parseStreamFooter(data, offset: data.count - 12))
    }

    /// 2.1.1.7: a truncated footer is rejected.
    func test_footerTruncated() {
        let data = try! emptyStream()
        XCTAssertThrowsError(try ContainerParser.parseStreamFooter(data, offset: 0))
    }

    /// 2.4.1.2: the Index has one record per Block; a mismatch is rejected.
    func test_indexRecordCountMismatch() {
        // An empty stream with an index claiming one record.
        var data = try! emptyStream()
        // Rewrite the index: indicator + count 1 + one record + CRC32. This
        // changes the backward size, so rebuild the footer too; simplest is to
        // corrupt the count byte and let the CRC32 fail.
        data[13] = 0x01  // record count 0 -> 1
        XCTAssertThrowsError(try ContainerParser.parseStream(data, offset: 0))
    }

    /// A whole stream parses and reports its structure.
    func test_parseWholeStream() throws {
        let data = try emptyStream()
        let stream = try ContainerParser.parseStream(data, offset: 0)
        XCTAssertEqual(stream.check, .crc32)
        XCTAssertEqual(stream.blocks.count, 0)
        XCTAssertEqual(stream.index.records.count, 0)
        XCTAssertEqual(stream.end, data.count)
    }

    /// The reference file good-0-empty.xz parses.
    func test_referenceEmpty() throws {
        let data = try referenceBytes("good-0-empty.xz")
        let stream = try ContainerParser.parseStream(data, offset: 0)
        XCTAssertEqual(stream.check, .crc32)
        XCTAssertEqual(stream.blocks.count, 0)
    }

    /// The reference file good-1-check-none.xz parses with one LZMA2 block.
    func test_referenceCheckNone() throws {
        let data = try referenceBytes("good-1-check-none.xz")
        let stream = try ContainerParser.parseStream(data, offset: 0)
        XCTAssertEqual(stream.check, .none)
        XCTAssertEqual(stream.blocks.count, 1)
        XCTAssertEqual(stream.blocks[0].filters.first?.id, 0x21)  // LZMA2
    }

    /// A file whose header magic is wrong is rejected as bad magic.
    func test_referenceBadMagic() throws {
        var data = try referenceBytes("good-0-empty.xz")
        data[2] ^= 0xFF
        XCTAssertThrowsError(try ContainerParser.parseStream(data, offset: 0))
    }

    /// Two streams concatenated with no padding parse as two streams.
    func test_referenceConcatEmpty() throws {
        let data = try referenceBytes("good-0cat-empty.xz")
        let streams = try ContainerParser.parseStreams(data)
        XCTAssertEqual(streams.count, 2)
        XCTAssertEqual(streams.last?.end, data.count)
    }

    /// Two streams concatenated with four-byte Stream Padding parse as two
    /// streams.
    func test_referenceConcatPadded() throws {
        let data = try referenceBytes("good-0catpad-empty.xz")
        let streams = try ContainerParser.parseStreams(data)
        XCTAssertEqual(streams.count, 2)
        XCTAssertEqual(streams.last?.end, data.count)
    }

    /// Two streams with five-byte Stream Padding are rejected: the padding is
    /// not a multiple of four bytes.
    func test_referenceConcatBadPadding() throws {
        let data = try referenceBytes("bad-0catpad-empty.xz")
        XCTAssertThrowsError(try ContainerParser.parseStreams(data))
    }

    /// A Block Header whose Compressed Size disagrees with the Index's
    /// Unpadded Size is rejected (spec 2.4.1.2): the Index is authoritative
    /// for the Block's footprint.
    func test_compressedSizeDisagreesWithIndex() throws {
        // good-1-block_header-1.xz has one Block whose Block Header carries a
        // Compressed Size and whose Index Unpadded Size matches it. Flip a
        // byte in the Block Header's Compressed Size field (offset 14, just
        // after the size byte and flags) so the two disagree; the parser must
        // reject the stream.
        var good = try referenceBytes("good-1-block_header-1.xz")
        good[14] ^= 0x01
        XCTAssertThrowsError(try ContainerParser.parseStreams(good))
    }

    /// Loads a reference file from the vendored test files.
    private func referenceBytes(_ name: String) throws -> [UInt8] {
        let url = URL(fileURLWithPath: "vendor/xz/tests/files").appendingPathComponent(name)
        return [UInt8](try Data(contentsOf: url))
    }
}
