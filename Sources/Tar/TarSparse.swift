import Foundation

/// A single sparse region: either a data fragment or a hole.
public struct SparseEntry: Sendable {
    /// The byte offset of the region start in the logical file.
    public let offset: Int64
    /// The length of the region in bytes.
    public let length: Int64
    /// The byte offset just past the region end.
    public var endOffset: Int64 { offset + length }

    public init(offset: Int64, length: Int64) {
        self.offset = offset
        self.length = length
    }
}

/// Parse the old-GNU sparse map from a header block.
///
/// The sparse array starts at byte 386 of the 512-byte header block and
/// holds up to 4 entries of 24 bytes each (12-byte offset, 12-byte length),
/// followed by a 1-byte isExtended flag at byte 482. The real size is at
/// bytes 483..495.
///
/// If the isExtended flag is set, continuation blocks follow in the stream.
/// Each continuation block holds 21 entries of 24 bytes each, followed by a
/// 1-byte isExtended flag at byte 504.
///
/// Returns the entries, the real size, and the number of continuation blocks
/// read (so the caller can advance the reader offset).
func parseOldGNUSparseMap(
    headerBlock: [UInt8],
    data: [UInt8],
    offset: Int
) throws -> (entries: [SparseEntry], realSize: Int64, blocksRead: Int) {
    let arrayStart = 386
    let arrayEnd = 483 // 386 + 97
    guard headerBlock.count >= arrayEnd else {
        throw TarError.malformed("sparse header too short")
    }
    // Parse the real size from bytes 483..495.
    guard let realSize = TarHeader.parseNumeric(headerBlock[483..<495]) else {
        throw TarError.malformed("invalid sparse real size")
    }
    // Parse the first block's entries.
    // The header block's sparse array starts at byte 386 and holds 4 entries
    // (96 bytes) plus a 1-byte isExtended flag at byte 482. We pass a 97-byte
    // slice so parseSparseArray computes maxEntries=4 and the flag at index 96.
    let firstBlock = Array(headerBlock[arrayStart..<arrayEnd])
    var entries: [SparseEntry] = []
    let first = parseSparseArray(firstBlock)
    entries.append(contentsOf: first.entries)
    var blocksRead = 0
    var isExtended = first.isExtended
    var curOffset = offset
    // Mirror Go's `for totalSize < maxSpecialFileSize`: the sparse map (the
    // header array plus every continuation block) must fit in
    // maxSpecialFileSize bytes.
    var totalSize = arrayEnd - arrayStart
    while isExtended {
        if totalSize >= maxSpecialFileSize {
            throw TarError.malformed("sparse map too long")
        }
        guard curOffset + 512 <= data.count else {
            throw TarError.malformed("truncated sparse continuation block")
        }
        let contBlock = Array(data[curOffset..<curOffset + 512])
        // Continuation blocks hold 21 entries from byte 0, flag at byte 504.
        let cont = parseSparseArray(contBlock)
        entries.append(contentsOf: cont.entries)
        isExtended = cont.isExtended
        blocksRead += 1
        curOffset += 512
        totalSize += 512
    }
    return (entries, realSize, blocksRead)
}

/// Parse a GNU sparse array from a block.
///
/// The array holds up to 21 entries of 24 bytes each (12-byte offset,
/// 12-byte length), followed by a 1-byte isExtended flag. The number of
/// entries is `count / 24` where `count` is the block length.
/// Returns the entries and whether more blocks follow.
func parseSparseArray(_ block: [UInt8]) -> (entries: [SparseEntry], isExtended: Bool) {
    let maxEntries = block.count / 24
    var entries: [SparseEntry] = []
    for i in 0..<maxEntries {
        let base = i * 24
        let offsetBytes = block[base..<base + 12]
        let lengthBytes = block[base + 12..<base + 24]
        // A zero offset byte marks the end of the array.
        // Use `.first` (not `[0]`): the slices carry a non-zero startIndex.
        if offsetBytes.first == 0x00 {
            break
        }
        guard let offset = TarHeader.parseNumeric(offsetBytes) else {
            continue
        }
        guard let length = TarHeader.parseNumeric(lengthBytes) else {
            continue
        }
        entries.append(SparseEntry(offset: offset, length: length))
    }
    // The isExtended flag is the last byte of the array.
    let flagIndex = maxEntries * 24
    let isExtended = flagIndex < block.count && block[flagIndex] > 0
    return (entries, isExtended)
}

/// Validate sparse entries against the logical file size.
///
/// Mirrors Go's `validateSparseEntries`: rejects negative values,
/// overflow, regions extending beyond the size, and overlapping or
/// out-of-order regions.
func validateSparseEntries(_ entries: [SparseEntry], size: Int64) -> Bool {
    if size < 0 {
        return false
    }
    var pre = SparseEntry(offset: 0, length: 0)
    for cur in entries {
        if cur.offset < 0 || cur.length < 0 {
            return false
        }
        if cur.offset > Int64.max - cur.length {
            return false
        }
        if cur.endOffset > size {
            return false
        }
        if pre.endOffset > cur.offset {
            return false
        }
        pre = cur
    }
    return true
}

/// Convert data fragments to holes (or vice versa).
///
/// Mirrors Go's `invertSparseEntries`: the input must be validated.
/// If the input is data fragments, the output is holes, and vice versa.
func invertSparseEntries(_ src: [SparseEntry], size: Int64) -> [SparseEntry] {
    var dst: [SparseEntry] = []
    var preOffset: Int64 = 0
    for cur in src {
        if cur.length == 0 {
            continue
        }
        let len = cur.offset - preOffset
        if len > 0 {
            dst.append(SparseEntry(offset: preOffset, length: len))
        }
        preOffset = cur.endOffset
    }
    let tailLen = size - preOffset
    if tailLen > 0 {
        dst.append(SparseEntry(offset: preOffset, length: tailLen))
    }
    return dst
}

/// Parse the PAX 0.1 sparse map from PAX records.
///
/// The PAX 0.1 form uses `GNU.sparse.numblocks` and `GNU.sparse.map` records.
/// The map is a comma-separated list of offset/length pairs.
func parsePAXSparseMap01(records: [String: String]) throws -> [SparseEntry] {
    guard let countStr = records["GNU.sparse.numblocks"] else {
        throw TarError.malformed("PAX sparse 0.1: missing GNU.sparse.numblocks")
    }
    guard let count = Int(countStr) else {
        throw TarError.malformed("PAX sparse 0.1: invalid GNU.sparse.numblocks")
    }
    guard let mapStr = records["GNU.sparse.map"] else {
        throw TarError.malformed("PAX sparse 0.1: missing GNU.sparse.map")
    }
    let parts = mapStr.split(separator: ",").map(String.init)
    guard parts.count == count * 2 else {
        throw TarError.malformed("PAX sparse 0.1: map has \(parts.count) values, want \(count * 2)")
    }
    var entries: [SparseEntry] = []
    for i in 0..<count {
        guard let off = Int64(parts[i * 2]) else {
            throw TarError.malformed("PAX sparse 0.1: invalid offset")
        }
        guard let len = Int64(parts[i * 2 + 1]) else {
            throw TarError.malformed("PAX sparse 0.1: invalid length")
        }
        entries.append(SparseEntry(offset: off, length: len))
    }
    return entries
}

/// Parse the PAX 1.0 sparse map from the data file content.
///
/// The PAX 1.0 form stores the sparse map in a data file named
/// `GNUSparseFile.N/name`. The content is:
///   - First line: the number of entries (decimal, newline-terminated)
///   - Then `2 * count` lines: offset, length, offset, length, ...
///     (each decimal, newline-terminated)
func parsePAXSparseMap10(data: [UInt8]) throws -> (entries: [SparseEntry], dataOffset: Int) {
    // Parse the count from the first line.
    guard let newlineIdx = data.firstIndex(of: 0x0A) else {
        throw TarError.malformed("PAX sparse 1.0: missing newline after count")
    }
    let countStr = String(bytes: data[0..<newlineIdx], encoding: .isoLatin1) ?? ""
    guard let count = Int(countStr) else {
        throw TarError.malformed("PAX sparse 1.0: invalid count")
    }
    // Mirror Go's overflow-resistant check: reject negative counts and
    // counts where 2*count would overflow.
    guard count >= 0, count <= Int.max / 2 else {
        throw TarError.malformed("PAX sparse 1.0: invalid count")
    }
    var pos = newlineIdx + 1
    var entries: [SparseEntry] = []
    for _ in 0..<count {
        // Parse offset.
        guard let offEnd = data[pos...].firstIndex(of: 0x0A) else {
            throw TarError.malformed("PAX sparse 1.0: missing newline after offset")
        }
        let offStr = String(bytes: data[pos..<offEnd], encoding: .isoLatin1) ?? ""
        guard let off = Int64(offStr) else {
            throw TarError.malformed("PAX sparse 1.0: invalid offset")
        }
        pos = offEnd + 1
        // Parse length.
        guard let lenEnd = data[pos...].firstIndex(of: 0x0A) else {
            throw TarError.malformed("PAX sparse 1.0: missing newline after length")
        }
        let lenStr = String(bytes: data[pos..<lenEnd], encoding: .isoLatin1) ?? ""
        guard let len = Int64(lenStr) else {
            throw TarError.malformed("PAX sparse 1.0: invalid length")
        }
        pos = lenEnd + 1
        entries.append(SparseEntry(offset: off, length: len))
    }
    // Go reads the map in 512-byte blocks, so the data fragments start at
    // the first 512-byte boundary after the map text.
    let dataOffset = ((pos + 511) / 512) * 512
    // Mirror Go's feedTokens bound: the map text must fit in
    // maxSpecialFileSize bytes of block-aligned reads.
    guard dataOffset <= maxSpecialFileSize else {
        throw TarError.malformed("PAX sparse 1.0: sparse map too long")
    }
    return (entries, dataOffset)
}

/// Read the content of a sparse file, expanding holes to zero bytes.
///
/// `physicalData` is the physical bytes (data fragments only), and
/// `holes` is the inverted sparse map (the zero regions).
/// Returns the full logical content.
func expandSparseContent(
    physicalData: [UInt8],
    holes: [SparseEntry],
    logicalSize: Int64
) -> [UInt8] {
    var result = [UInt8](repeating: 0, count: Int(logicalSize))
    var dataPos = 0
    var logicalPos = 0
    for hole in holes {
        // Copy data from before this hole. Clamp to the physical bytes
        // actually present so a short physical stream can't trap.
        let dataLen = Int(hole.offset) - logicalPos
        if dataLen > 0 {
            let avail = physicalData.count - dataPos
            let copyLen = min(dataLen, avail)
            if copyLen > 0 {
                result[logicalPos..<logicalPos + copyLen] = physicalData[dataPos..<dataPos + copyLen]
                dataPos += copyLen
            }
        }
        // Skip the hole (already zero).
        logicalPos = Int(hole.endOffset)
    }
    // Copy any remaining data after the last hole, clamped to the room left
    // in the logical content (physical padding must not overflow it).
    if dataPos < physicalData.count {
        let avail = physicalData.count - dataPos
        let room = result.count - logicalPos
        let copyLen = min(avail, room)
        if copyLen > 0 {
            result[logicalPos..<logicalPos + copyLen] = physicalData[dataPos..<dataPos + copyLen]
        }
    }
    return result
}
