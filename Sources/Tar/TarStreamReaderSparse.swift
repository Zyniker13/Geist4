import Foundation

/// Sparse-file handling for `TarStreamReader`.
///
/// `parseOldGNUSparseMap` reads an old-GNU (type `S`) sparse map from the
/// header block, pulling the continuation blocks from the `BufferedSource`.
/// It is a line-for-line mirror of the one-shot `parseOldGNUSparseMap`; the
/// only difference is that the continuation blocks are pulled from the
/// `BufferedSource` instead of read out of a `[UInt8]` slice.
extension TarStreamReader {
    /// Parse an old-GNU sparse map from a header block, pulling continuation
    /// blocks from the source.
    ///
    /// Mirrors the one-shot `parseOldGNUSparseMap` exactly, including the
    /// `maxSpecialFileSize` budget and every error message. The only
    /// difference is that continuation blocks are pulled from the
    /// `BufferedSource` instead of read out of a `[UInt8]` slice.
    ///
    /// - Returns: the entries, the real size, and the number of continuation
    ///   blocks read (the source is advanced past them).
    mutating func parseOldGNUSparseMap(
        headerBlock: [UInt8]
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
        let firstBlock = Array(headerBlock[arrayStart..<arrayEnd])
        var entries: [SparseEntry] = []
        let first = parseSparseArray(firstBlock)
        entries.append(contentsOf: first.entries)
        var blocksRead = 0
        var isExtended = first.isExtended
        // Mirror Go's `for totalSize < maxSpecialFileSize`: the sparse map
        // (the header array plus every continuation block) must fit in
        // maxSpecialFileSize bytes.
        var totalSize = arrayEnd - arrayStart
        while isExtended {
            if totalSize >= maxSpecialFileSize {
                throw TarError.malformed("sparse map too long")
            }
            guard let contBlock = try source.takeExactly(512) else {
                throw TarError.malformed("truncated sparse continuation block")
            }
            // Continuation blocks hold 21 entries from byte 0, flag at byte 504.
            let cont = parseSparseArray(contBlock)
            entries.append(contentsOf: cont.entries)
            isExtended = cont.isExtended
            blocksRead += 1
            totalSize += 512
        }
        return (entries, realSize, blocksRead)
    }
}
