import Foundation

/// The integrity check a stream or block uses (spec section 2.1.1.8).
public enum CheckType: UInt8, Sendable {
    case none = 0
    case crc32 = 1
    case crc64 = 4
    case sha256 = 10

    /// The size of this check in bytes, as stored after a Block's compressed
    /// data (spec 2.1.1.8 and 2.4.1.2).
    public var size: Int {
        switch self {
        case .none: return 0
        case .crc32: return 4
        case .crc64: return 8
        case .sha256: return 32
        }
    }
}

/// The filter flags of a block (spec section 2.4.6.2 and 2.4.6.3).
public struct FilterFlags: Sendable, Equatable {
    /// The filter id (for example 0x21 for LZMA2, 0x03 for delta).
    public var id: UInt64
    /// The filter properties, raw bytes.
    public var properties: [UInt8]

    public init(id: UInt64, properties: [UInt8]) {
        self.id = id
        self.properties = properties
    }
}

/// A decoded block header (spec section 2.4.6).
public struct BlockHeader: Sendable {
    /// The Block Header Size field value in bytes.
    public var headerSize: Int
    /// The Block Flags.
    public var flags: UInt8
    /// The Compressed Size, or nil when the flag says it is unknown.
    public var compressedSize: UInt64?
    /// The Uncompressed Size, or nil when the flag says it is unknown.
    public var uncompressedSize: UInt64?
    /// The filter flags, in order.
    public var filters: [FilterFlags]
    /// Whether the Integrity Check is skipped (Block Flags bit 0x01 with
    /// version 1).
    public var ignoreCheck: Bool

    public init(headerSize: Int, flags: UInt8, compressedSize: UInt64?,
                uncompressedSize: UInt64?, filters: [FilterFlags],
                ignoreCheck: Bool) {
        self.headerSize = headerSize
        self.flags = flags
        self.compressedSize = compressedSize
        self.uncompressedSize = uncompressedSize
        self.filters = filters
        self.ignoreCheck = ignoreCheck
    }
}

/// One record of the Index (spec section 2.4.1.2).
public struct IndexRecord: Sendable, Equatable {
    /// The Unpadded Size: the compressed size of the Block plus its Block
    /// Header and padding.
    public var unpaddedSize: UInt64
    /// The Uncompressed Size, or nil when the record is for an uncompressed
    /// Block.
    public var uncompressedSize: UInt64?

    public init(unpaddedSize: UInt64, uncompressedSize: UInt64?) {
        self.unpaddedSize = unpaddedSize
        self.uncompressedSize = uncompressedSize
    }
}

/// The decoded Index (spec section 2.4.1).
public struct Index: Sendable {
    /// The records, in order.
    public var records: [IndexRecord]
    /// The Stream Padding after the records, in bytes.
    public var padding: Int

    public init(records: [IndexRecord], padding: Int) {
        self.records = records
        self.padding = padding
    }
}

/// The Stream Footer (spec section 2.1.1.7).
public struct StreamFooter: Sendable {
    /// The CRC32 of the CRC32 + Backward Size + Stream Flags + CRC32 fields.
    public var crc32: UInt32
    /// The Backward Size: the size of the Index and Stream Padding, in bytes
    /// times four.
    public var backwardSize: UInt64
    /// The Stream Flags.
    public var check: CheckType
    /// Whether the stream has a known size (Backward Size is not "unknown").
    public var hasKnownSize: Bool

    public init(crc32: UInt32, backwardSize: UInt64, check: CheckType,
                hasKnownSize: Bool) {
        self.crc32 = crc32
        self.backwardSize = backwardSize
        self.check = check
        self.hasKnownSize = hasKnownSize
    }
}

/// Parses the .xz container: the Stream Header, Block Headers, the Index, and
/// the Stream Footer (spec sections 2.1 and 2.4).
///
/// This is the M1 container parser. It reads the structure of a stream without
/// decoding the LZMA2 data (that is M2). With stored LZMA2 chunks only for
/// now, the block's compressed data is skipped by its Compressed Size.
public struct ContainerParser {
    /// The six Stream Header magic bytes (spec 2.1.1.1).
    public static let headerMagic: [UInt8] = [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]
    /// The two Stream Footer magic bytes (spec 2.1.1.7).
    public static let footerMagic: [UInt8] = [0x59, 0x5A]
    /// The Index Indicator byte that precedes the Index (spec 2.4.1.2).
    public static let indexIndicator: UInt8 = 0x00

    /// Parse the Stream Header at `offset`.
    ///
    /// - Returns: the check type and the offset just past the header.
    /// - Throws: `XZError` when the magic, CRC32, or Stream Flags are invalid.
    public static func parseStreamHeader(_ data: [UInt8], offset: Int) throws -> (check: CheckType, next: Int) {
        // Magic bytes.
        guard offset + 6 <= data.count else {
            throw XZError.truncated(offset: Int64(offset))
        }
        guard Array(data[offset..<offset + 6]) == headerMagic else {
            throw XZError.badMagic(offset: Int64(offset))
        }
        // Stream Flags (two bytes) then CRC32 (four bytes, little-endian).
        guard offset + 12 <= data.count else {
            throw XZError.truncated(offset: Int64(offset))
        }
        let flagsOffset = offset + 6
        let flags0 = data[flagsOffset]
        let flags1 = data[flagsOffset + 1]
        // Reserved bits must be unset: the first byte must be 0x00 and the
        // high nibble of the second byte must be clear (spec 2.1.1.2).
        if flags0 != 0x00 || (flags1 & 0xF0) != 0 {
            throw XZError.malformed(rule: "reserved Stream Header flags set", offset: Int64(flagsOffset))
        }
        guard let check = CheckType(rawValue: flags1 & 0x0F) else {
            throw XZError.malformed(rule: "unknown check type", offset: Int64(flagsOffset + 1))
        }
        // CRC32 over the Stream Flags.
        let storedCRC = UInt32(data[flagsOffset + 2])
            | (UInt32(data[flagsOffset + 3]) << 8)
            | (UInt32(data[flagsOffset + 4]) << 16)
            | (UInt32(data[flagsOffset + 5]) << 24)
        let computedCRC = Checksum.crc32(Array(data[flagsOffset..<flagsOffset + 2]))
        if storedCRC != computedCRC {
            throw XZError.integrityCheckFailed(offset: Int64(flagsOffset + 2), check: "Stream Header CRC32")
        }
        return (check, offset + 12)
    }

    /// Parse the Stream Footer, which occupies the last 12 bytes of a stream.
    ///
    /// - Returns: the footer and the offset of its first byte.
    /// - Throws: `XZError` when the magic, CRC32, or Stream Flags are invalid.
    public static func parseStreamFooter(_ data: [UInt8], offset: Int) throws -> (footer: StreamFooter, start: Int) {
        // The footer is 12 bytes: CRC32 (4) + Backward Size (4) + Stream
        // Flags (2) + Footer Magic (2).
        guard offset + 12 <= data.count else {
            throw XZError.truncated(offset: Int64(offset))
        }
        // Footer magic at the end.
        guard Array(data[offset + 10..<offset + 12]) == footerMagic else {
            throw XZError.badMagic(offset: Int64(offset + 10))
        }
        let storedCRC = UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
        let backwardSizeRaw = UInt64(data[offset + 4])
            | (UInt64(data[offset + 5]) << 8)
            | (UInt64(data[offset + 6]) << 16)
            | (UInt64(data[offset + 7]) << 24)
        let flags0 = data[offset + 8]
        let flags1 = data[offset + 9]
        if flags0 != 0x00 || (flags1 & 0xF0) != 0 {
            throw XZError.malformed(rule: "reserved Stream Footer flags set", offset: Int64(offset + 8))
        }
        guard let check = CheckType(rawValue: flags1 & 0x0F) else {
            throw XZError.malformed(rule: "unknown check type", offset: Int64(offset + 9))
        }
        // CRC32 over the Backward Size + Stream Flags (six bytes).
        let computedCRC = Checksum.crc32(Array(data[offset + 4..<offset + 10]))
        if storedCRC != computedCRC {
            throw XZError.integrityCheckFailed(offset: Int64(offset), check: "Stream Footer CRC32")
        }
        // Backward Size: the stored value plus one, times four. A stored
        // value of 0xFFFFFFFF means the size is unknown.
        let hasKnownSize = backwardSizeRaw != 0xFFFFFFFF
        let backwardSize = hasKnownSize ? (backwardSizeRaw + 1) * 4 : 0
        let footer = StreamFooter(crc32: storedCRC, backwardSize: backwardSize,
                                  check: check, hasKnownSize: hasKnownSize)
        return (footer, offset)
    }

    /// Parse a Block Header at `offset`.
    ///
    /// - Returns: the block header and the offset just past it.
    /// - Throws: `XZError` when the header is malformed.
    public static func parseBlockHeader(_ data: [UInt8], offset: Int, check: CheckType) throws -> (header: BlockHeader, next: Int) {
        // Block Header Size (one byte): the size in bytes is (byte + 1) * 4.
        guard offset < data.count else {
            throw XZError.truncated(offset: Int64(offset))
        }
        let sizeByte = data[offset]
        let headerSize = (Int(sizeByte) + 1) * 4
        guard offset + headerSize <= data.count else {
            throw XZError.truncated(offset: Int64(offset))
        }
        let block = Array(data[offset..<offset + headerSize])
        // The last four bytes are the CRC32 over the preceding bytes.
        let bodyCount = headerSize - 4
        let storedCRC = UInt32(block[bodyCount])
            | (UInt32(block[bodyCount + 1]) << 8)
            | (UInt32(block[bodyCount + 2]) << 16)
            | (UInt32(block[bodyCount + 3]) << 24)
        let computedCRC = Checksum.crc32(Array(block[0..<bodyCount]))
        if storedCRC != computedCRC {
            throw XZError.integrityCheckFailed(offset: Int64(offset + bodyCount), check: "Block Header CRC32")
        }
        // Block Flags (second byte).
        let flags = block[1]
        // Bits 0x3C are reserved and must be clear.
        if (flags & 0x3C) != 0 {
            throw XZError.malformed(rule: "reserved Block Header flags set", offset: Int64(offset + 1))
        }
        let ignoreCheck = (flags & 0x01) != 0
        var pos = 2
        // Compressed Size (flag 0x40).
        var compressedSize: UInt64? = nil
        if (flags & 0x40) != 0 {
            let (v, next) = try VLI.decode(block, offset: pos)
            if v == 0 {
                throw XZError.malformed(rule: "Compressed Size is zero", offset: Int64(offset + pos))
            }
            compressedSize = v
            pos = next
        }
        // Uncompressed Size (flag 0x80).
        var uncompressedSize: UInt64? = nil
        if (flags & 0x80) != 0 {
            let (v, next) = try VLI.decode(block, offset: pos)
            uncompressedSize = v
            pos = next
        }
        // Filter Flags: the number of filters is (flags & 0x03) + 1.
        let filterCount = Int(flags & 0x03) + 1
        var filters: [FilterFlags] = []
        for _ in 0..<filterCount {
            let (id, afterId) = try VLI.decode(block, offset: pos)
            pos = afterId
            let (propsSize, afterSize) = try VLI.decode(block, offset: pos)
            pos = afterSize
            guard pos + Int(propsSize) <= bodyCount else {
                throw XZError.malformed(rule: "filter properties run past the Block Header", offset: Int64(offset + pos))
            }
            let props = Array(block[pos..<pos + Int(propsSize)])
            pos += Int(propsSize)
            filters.append(FilterFlags(id: id, properties: props))
        }
        // Padding: the rest of the header must be zero bytes.
        while pos < bodyCount {
            if block[pos] != 0x00 {
                throw XZError.malformed(rule: "non-zero Block Header padding", offset: Int64(offset + pos))
            }
            pos += 1
        }
        let header = BlockHeader(headerSize: headerSize, flags: flags,
                                 compressedSize: compressedSize,
                                 uncompressedSize: uncompressedSize,
                                 filters: filters, ignoreCheck: ignoreCheck)
        return (header, offset + headerSize)
    }

    /// Parse the Index at `offset`, given the size of the Index and Stream
    /// Padding together (the footer's Backward Size).
    ///
    /// The Index is: the Index Indicator (one zero byte), the Number of
    /// Records, that many records, the Stream Padding (zero bytes), and a
    /// trailing CRC32 over everything before it.
    ///
    /// - Returns: the index and the offset just past the Index CRC32.
    /// - Throws: `XZError` when the index is malformed or its CRC32 disagrees.
    public static func parseIndex(_ data: [UInt8], offset: Int, backwardSize: Int) throws -> (index: Index, next: Int) {
        guard backwardSize >= 6, offset + backwardSize <= data.count else {
            throw XZError.truncated(offset: Int64(offset))
        }
        let endIndex = offset + backwardSize
        // The Index Indicator (one zero byte) precedes the Index.
        guard data[offset] == indexIndicator else {
            throw XZError.malformed(rule: "missing Index Indicator", offset: Int64(offset))
        }
        var pos = offset + 1
        // Number of Records.
        let (count, afterCount) = try VLI.decode(data, offset: pos)
        pos = afterCount
        if count > UInt64(data.count) {
            throw XZError.malformed(rule: "Index record count too large", offset: Int64(offset))
        }
        var records: [IndexRecord] = []
        records.reserveCapacity(Int(count))
        for _ in 0..<count {
            // Unpadded Size, then Uncompressed Size. A zero Uncompressed Size
            // marks an uncompressed Block; the field is still present.
            let (unpadded, afterUnpadded) = try VLI.decode(data, offset: pos)
            pos = afterUnpadded
            let (u, afterU) = try VLI.decode(data, offset: pos)
            pos = afterU
            records.append(IndexRecord(unpaddedSize: unpadded,
                                       uncompressedSize: u == 0 ? nil : u))
        }
        // Stream Padding: zero bytes between the records and the CRC32. The
        // CRC32 is the last four bytes of the Index region.
        let crcOffset = endIndex - 4
        guard pos <= crcOffset else {
            throw XZError.malformed(rule: "Index records run past the Index", offset: Int64(pos))
        }
        while pos < crcOffset {
            if data[pos] != 0x00 {
                throw XZError.malformed(rule: "non-zero Index padding", offset: Int64(pos))
            }
            pos += 1
        }
        // CRC32 over the Index (indicator through padding).
        let storedCRC = UInt32(data[crcOffset])
            | (UInt32(data[crcOffset + 1]) << 8)
            | (UInt32(data[crcOffset + 2]) << 16)
            | (UInt32(data[crcOffset + 3]) << 24)
        let computedCRC = Checksum.crc32(Array(data[offset..<crcOffset]))
        if storedCRC != computedCRC {
            throw XZError.integrityCheckFailed(offset: Int64(crcOffset), check: "Index CRC32")
        }
        let padding = crcOffset - pos
        let index = Index(records: records, padding: padding)
        return (index, endIndex)
    }

    /// One parsed stream: its header, blocks, index, and footer.
    public struct Stream: Sendable {
        public var check: CheckType
        public var blocks: [BlockHeader]
        public var index: Index
        public var footer: StreamFooter
        /// The offset just past the stream (the start of the next stream, or
        /// the end of the input).
        public var end: Int
        /// Each Block's compressed data: its offset in the input and its
        /// length in bytes. The LZMA2 data of a Block is exactly these bytes;
        /// the decoder feeds them to the LZMA2 decoder. One entry per Block,
        /// in the same order as `blocks`.
        public var blockData: [(offset: Int, length: Int)]
    }

    /// Parse one stream at `offset`: the Stream Header, the Block Headers of
    /// every Block, the Index, and the Stream Footer.
    ///
    /// The Block Headers are read in order; the compressed data of each Block
    /// is skipped using its Compressed Size (decoding the LZMA2 data is M2).
    /// When a Block Header has no Compressed Size, the Block's data runs to
    /// the Index, which is found via the footer's Backward Size.
    ///
    /// - Throws: `XZError` when the stream is malformed.
    public static func parseStream(_ data: [UInt8], offset: Int) throws -> Stream {
        let (check, afterHeader) = try parseStreamHeader(data, offset: offset)
        // The footer is the last 12 bytes of the stream's footer-to-index
        // region, but Stream Padding may sit between the footer and the next
        // stream. Find the stream's end (where the next header magic begins or
        // the data ends), then locate the footer by scanning backward from the
        // end for a valid Stream Footer.
        let streamEnd = endOfStream(data, afterOffset: offset + 6)
        let footerOffset = try findStreamFooter(data, searchEnd: streamEnd)
        guard footerOffset >= afterHeader else {
            throw XZError.truncated(offset: Int64(afterHeader))
        }
        let (footer, _) = try parseStreamFooter(data, offset: footerOffset)
        if footer.check != check {
            throw XZError.malformed(rule: "Stream Footer check disagrees with the Stream Header", offset: Int64(footerOffset))
        }
        guard footer.hasKnownSize else {
            throw XZError.malformed(rule: "unknown Backward Size is not supported in 0.1.0", offset: Int64(footerOffset))
        }
        let indexStart = footerOffset - Int(footer.backwardSize)
        guard indexStart >= afterHeader else {
            throw XZError.malformed(rule: "Backward Size runs past the Block Headers", offset: Int64(footerOffset))
        }
        // Parse the Index first: it holds one record per Block, and each
        // record's Unpadded Size is exactly that Block's header + check +
        // compressed size. The Index's Unpadded Sizes therefore give each
        // Block's footprint without needing to scan the compressed data.
        let (index, afterIndex) = try parseIndex(data, offset: indexStart, backwardSize: Int(footer.backwardSize))
        guard afterIndex == footerOffset else {
            throw XZError.malformed(rule: "Index does not end at the Stream Footer", offset: Int64(afterIndex))
        }
        // Walk the Blocks using the Index's Unpadded Sizes. Each Block's
        // footprint is its Unpadded Size rounded up to a multiple of four
        // bytes (spec 2.4.1.2).
        var blocks: [BlockHeader] = []
        var blockData: [(offset: Int, length: Int)] = []
        var pos = afterHeader
        for record in index.records {
            guard pos < indexStart else {
                throw XZError.malformed(rule: "Block runs past the Index", offset: Int64(pos))
            }
            let (block, _) = try parseBlockHeader(data, offset: pos, check: check)
            blocks.append(block)
            // The Unpadded Size must be at least the header plus the check.
            let unpadded = Int(record.unpaddedSize)
            guard unpadded >= block.headerSize + check.size else {
                throw XZError.malformed(rule: "Index Unpadded Size is smaller than the Block Header", offset: Int64(pos))
            }
            // When the Block Header carries a Compressed Size, it must agree
            // with the Index's Unpadded Size: unpadded = header + check +
            // compressed (spec 2.4.1.2). A disagreement is malformed.
            if let compressed = block.compressedSize {
                let expected = UInt64(unpadded - block.headerSize - check.size)
                guard compressed == expected else {
                    throw XZError.malformed(
                        rule: "Block Header Compressed Size (\(compressed)) disagrees with the Index Unpadded Size",
                        offset: Int64(pos))
                }
            }
            // The Block's compressed data is the LZMA2 stream: it starts after
            // the Block Header and runs for (unpadded - header - check) bytes,
            // or to the Index when the Block Header has no Compressed Size.
            let dataOffset = pos + block.headerSize
            let dataLength: Int
            if let compressed = block.compressedSize {
                dataLength = Int(compressed)
            } else {
                dataLength = unpadded - block.headerSize - check.size
            }
            guard dataOffset + dataLength <= indexStart else {
                throw XZError.malformed(rule: "Block data runs past the Index", offset: Int64(dataOffset))
            }
            blockData.append((offset: dataOffset, length: dataLength))
            let padded = (unpadded + 3) & ~3
            guard padded >= 0, pos + padded <= indexStart else {
                throw XZError.malformed(rule: "Block data runs past the Index", offset: Int64(pos))
            }
            pos = pos + padded
        }
        guard pos == indexStart else {
            throw XZError.malformed(
                rule: "Blocks end at \(pos) but the Index starts at \(indexStart)",
                offset: Int64(pos))
        }
        // The Index has one record per Block, so its record count must match
        // the number of Block Headers parsed (spec 2.4.1.2).
        guard index.records.count == blocks.count else {
            throw XZError.malformed(
                rule: "Index has \(index.records.count) records but \(blocks.count) Block Headers were parsed",
                offset: Int64(indexStart))
        }
        // Stream Padding sits between the footer and the next stream (or the
        // end of the data). It must be zero bytes and a multiple of four
        // bytes long (spec 2.1.1.6).
        let paddingStart = footerOffset + 12
        let paddingLength = streamEnd - paddingStart
        guard paddingLength >= 0, paddingLength % 4 == 0 else {
            throw XZError.malformed(rule: "Stream Padding is not a multiple of four bytes", offset: Int64(paddingStart))
        }
        var padPos = paddingStart
        while padPos < streamEnd {
            if data[padPos] != 0x00 {
                throw XZError.malformed(rule: "non-zero Stream Padding", offset: Int64(padPos))
            }
            padPos += 1
        }
        return Stream(check: check, blocks: blocks, index: index, footer: footer,
                      end: streamEnd, blockData: blockData)
    }

    /// Find the offset of the Stream Footer at or before `searchEnd`.
    ///
    /// The footer is 12 bytes ending with the footer magic. Scan backward from
    /// `searchEnd` for a position whose 12 bytes parse as a valid footer; the
    /// first valid one is the stream's footer. Stream Padding may sit between
    /// the footer and `searchEnd`.
    ///
    /// - Throws: `XZError` when no valid footer is found.
    private static func findStreamFooter(_ data: [UInt8], searchEnd: Int) throws -> Int {
        var pos = searchEnd - 12
        while pos >= 0 {
            if let _ = try? parseStreamFooter(data, offset: pos) {
                return pos
            }
            pos -= 1
        }
        throw XZError.malformed(rule: "no valid Stream Footer found", offset: Int64(searchEnd))
    }

    /// Find the end of the stream that starts at `offset`: the position just
    /// past its Stream Footer. For concatenated streams the stream ends where
    /// the next Stream Header magic begins; otherwise it ends at the data.
    ///
    /// The scan starts at `afterOffset`, just past the first stream's magic,
    /// so the stream's own header is not mistaken for the next one.
    private static func endOfStream(_ data: [UInt8], afterOffset: Int) -> Int {
        var pos = afterOffset
        while pos + 6 <= data.count {
            if Array(data[pos..<pos + 6]) == headerMagic {
                return pos
            }
            pos += 1
        }
        return data.count
    }

    /// Parse every stream in `data`, which may hold several streams
    /// concatenated back to back (spec 2.1.1.1 and the reference README's
    /// "concatenated" cases).
    ///
    /// - Returns: the streams, in order.
    /// - Throws: `XZError` when any stream is malformed.
    public static func parseStreams(_ data: [UInt8]) throws -> [Stream] {
        var streams: [Stream] = []
        var offset = 0
        while offset < data.count {
            // A stream starts with the Stream Header magic. Skip any leading
            // zero bytes only at the very start is not allowed; the spec says
            // streams are concatenated with no separator, so a stream must
            // start exactly where the previous one ended.
            let stream = try parseStream(data, offset: offset)
            streams.append(stream)
            offset = stream.end
        }
        return streams
    }
}
