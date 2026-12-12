import Foundation

extension TarStreamReader {
    /// Read up to `maxSize` bytes of the current entry's content.
    ///
    /// Returns `nil` when the content is exhausted or there is no current
    /// entry. The caller must call `next()` before calling this method, and
    /// must call it again after the content is exhausted to advance to the
    /// next entry.
    ///
    /// - Parameter maxSize: the maximum number of bytes to return.
    /// - Returns: the next piece of content, or `nil` at the end of the
    ///   content.
    public mutating func readContentPiece(maxSize: Int) throws -> [UInt8]? {
        guard maxSize > 0 else { return nil }
        // Header-only entries have no content and no padding.
        if isHeaderOnly {
            return nil
        }
        // Content exhausted: skip the block padding that follows it.
        if contentRead >= contentSize {
            if !contentPaddingSkipped {
                let pad = blockPadding(contentSize)
                if pad > 0 {
                    guard try source.takeExactly(Int(pad)) != nil else {
                        throw TarError.malformed("truncated file content")
                    }
                }
                contentPaddingSkipped = true
            }
            return nil
        }
        // For PAX 1.0 sparse, the first piece must parse the sparse map
        // from the content and skip the map region.
        if isSparse, pax10DataOffset == nil, sparseEntries == nil,
           isPax10Sparse {
            try parsePax10MapFromContent()
        }
        let remaining = contentSize - contentRead
        let toRead = Int(min(Int64(maxSize), remaining))
        guard let piece = try source.takeExactly(toRead) else {
            throw TarError.malformed("truncated file content")
        }
        contentRead += Int64(piece.count)
        return piece
    }

    /// Parse the PAX 1.0 sparse map from the start of the content.
    ///
    /// The map lives at the beginning of the physical content. This reads
    /// the map text, parses it, and advances `contentRead` past it so
    /// subsequent `readContentPiece` calls return only the data fragments.
    ///
    /// The map text is: a count line, then `2 * count` offset/length lines.
    /// The data fragments start at the first 512-byte boundary after the
    /// map text. Any bytes between the end of the map text and that boundary
    /// are padding and are skipped.
    private mutating func parsePax10MapFromContent() throws {
        // Read the count line.
        guard let countLine = try readLine() else {
            throw TarError.malformed("truncated PAX sparse 1.0 map")
        }
        guard let count = Int(countLine), count >= 0, count <= Int.max / 2 else {
            throw TarError.malformed("PAX sparse 1.0: invalid count")
        }
        // Read the offset/length pairs.
        var entries: [SparseEntry] = []
        for _ in 0..<count {
            guard let offLine = try readLine() else {
                throw TarError.malformed("truncated PAX sparse 1.0 map")
            }
            guard let off = Int64(offLine) else {
                throw TarError.malformed("PAX sparse 1.0: invalid offset")
            }
            guard let lenLine = try readLine() else {
                throw TarError.malformed("truncated PAX sparse 1.0 map")
            }
            guard let len = Int64(lenLine) else {
                throw TarError.malformed("PAX sparse 1.0: invalid length")
            }
            entries.append(SparseEntry(offset: off, length: len))
        }
        // The map text ends at `contentRead` bytes. The data fragments start
        // at the first 512-byte boundary after that.
        let mapEnd = contentRead
        let dataOffset = ((mapEnd + 511) / 512) * 512
        guard dataOffset <= Int64(maxSpecialFileSize) else {
            throw TarError.malformed("PAX sparse 1.0: sparse map too long")
        }
        // Skip the padding between the map text and the data fragments.
        let padding = Int(dataOffset - mapEnd)
        if padding > 0 {
            guard try source.takeExactly(padding) != nil else {
                throw TarError.malformed("truncated PAX sparse 1.0 map")
            }
        }
        pax10DataOffset = Int(dataOffset)
        sparseEntries = entries
        contentRead = dataOffset
        guard !isHeaderOnly && validateSparseEntries(entries, size: logicalSize ?? 0) else {
            throw TarError.malformed("invalid sparse entries")
        }
    }

    /// Read a newline-terminated line from the content.
    ///
    /// Returns the line without the trailing newline, or `nil` at EOF.
    /// Advances `contentRead` past the line (including the newline).
    private mutating func readLine() throws -> String? {
        var line: [UInt8] = []
        while true {
            guard let byte = try source.takeExactly(1) else {
                return nil
            }
            if byte[0] == 0x0A {
                contentRead += Int64(line.count) + 1
                return String(bytes: line, encoding: .isoLatin1)
            }
            line.append(byte[0])
        }
    }

    /// Set up the content state for the current entry.
    ///
    /// This is called from `next()` after the header has been parsed. It
    /// determines the logical and physical content sizes and stores the
    /// sparse info, without reading any content bytes.
    ///
    /// - Returns: the logical size, the physical size, and the name (which
    ///   a PAX sparse map may override).
    mutating func setupContentState(
        header: TarHeader,
        name: String,
        typeFlag: UInt8,
        size: Int64,
        paxRecords: [String: String]?
    ) throws -> (logicalSize: Int64, physicalSize: Int64, name: String) {
        var sparseEntries: [SparseEntry]? = nil
        var logicalSize: Int64? = nil
        var physicalSize = size
        var isPax10Sparse = false
        var name = name

        if typeFlag == 0x53 {
            // Old-GNU sparse: type 'S'.
            let sparse = try parseOldGNUSparseMap(headerBlock: lastHeaderBlock)
            logicalSize = sparse.realSize
            physicalSize = header.size
            guard !isHeaderOnlyType(typeFlag) && validateSparseEntries(sparse.entries, size: sparse.realSize) else {
                throw TarError.malformed("invalid sparse entries")
            }
            sparseEntries = sparse.entries
        } else if let rec = paxRecords,
                  rec.keys.contains(where: { $0.hasPrefix("GNU.sparse.") }) {
            // PAX sparse.
            let major = rec["GNU.sparse.major"] ?? ""
            let minor = rec["GNU.sparse.minor"] ?? ""
            var is1x0 = false
            var isSparse = false
            if major == "0" && (minor == "0" || minor == "1") {
                is1x0 = false
                isSparse = true
            } else if major == "1" && minor == "0" {
                is1x0 = true
                isSparse = true
            } else if major != "" || minor != "" {
                // Unknown version: not sparse.
                isSparse = false
            } else if let map = rec["GNU.sparse.map"], !map.isEmpty {
                is1x0 = false
                isSparse = true
            }
            if isSparse {
                format = format.intersection(.pax)
                if let sparseName = rec["GNU.sparse.name"], !sparseName.isEmpty {
                    name = sparseName
                }
                var sizeStr = rec["GNU.sparse.size"] ?? ""
                if sizeStr.isEmpty {
                    sizeStr = rec["GNU.sparse.realsize"] ?? ""
                }
                if !sizeStr.isEmpty {
                    guard let newLogicalSize = Int64(sizeStr) else {
                        throw TarError.malformed("invalid PAX sparse size")
                    }
                    logicalSize = newLogicalSize
                }
                if is1x0 {
                    // PAX 1.0: the sparse map is at the start of the
                    // physical content. We'll parse it after reading.
                    isPax10Sparse = true
                } else {
                    // PAX 0.0/0.1: the sparse map is in the PAX records.
                    let entries = try parsePAXSparseMap01(records: rec)
                    sparseEntries = entries
                }
                guard !isHeaderOnlyType(typeFlag) && validateSparseEntries(sparseEntries ?? [], size: logicalSize ?? 0) else {
                    throw TarError.malformed("invalid sparse entries")
                }
            }
        }

        // Store the content state.
        let logicalSizeVal: Int64
        if let lSize = logicalSize {
            logicalSizeVal = lSize
        } else {
            logicalSizeVal = size
        }
        contentSize = physicalSize
        contentRead = 0
        contentPaddingSkipped = false
        isHeaderOnly = isHeaderOnlyType(typeFlag)
        isSparse = (typeFlag == 0x53) || (paxRecords?.keys.contains(where: { $0.hasPrefix("GNU.sparse.") }) ?? false)
        self.sparseEntries = sparseEntries
        self.logicalSize = logicalSize
        self.pax10DataOffset = nil
        self.isPax10Sparse = isPax10Sparse
        return (logicalSizeVal, physicalSize, name)
    }
}
